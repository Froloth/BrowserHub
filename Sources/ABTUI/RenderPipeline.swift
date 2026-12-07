/// Work done by one render pass. Tests assert on these to keep updates proportional to the change.
public struct PassCounters: Sendable, Equatable {
    /// View bodies and slot scopes that were evaluated.
    public var evaluatedSubtrees = 0
    /// Texts that had to be wrapped because no cached layout fitted.
    public var shapedTexts = 0
    /// Nodes whose layout was computed instead of reused.
    public var layoutVisits = 0
    /// Text layouts answered by the cache.
    public var reusedCachedTextLayouts = 0
    /// Cells that differ from the previous frame.
    public var dirtyCells = 0

    public init() {}
}

/// The state one render pass works from.
public struct RenderInput: Sendable {
    public var store: SlotStore
    /// Slots changed since the previous pass.
    public var dirty: SlotMask
    public var size: CellSize
    /// Serial of the focused control.
    public var focus: Int?
    /// Scroll requests since the previous pass, oldest first.
    public var scrolls: [ScrollCommand] = []

    public init(store: SlotStore, dirty: SlotMask, size: CellSize, focus: Int? = nil) {
        self.store = store
        self.dirty = dirty
        self.size = size
        self.focus = focus
    }
}

/// A text shaped outside the pipeline, for `RenderPipeline.supply(_:)`.
public struct SuppliedText: Sendable {
    public var request: TextShapeRequest
    public var shaped: ShapedText

    public init(request: TextShapeRequest, shaped: ShapedText) {
        self.request = request
        self.shaped = shaped
    }
}

public struct RenderOutput: Sendable {
    public var frame: ANSIFrame
    public var buffer: CellBuffer
    public var interaction: InteractionMap
    /// Rectangles of `.geometry` views that changed. The owner of the store applies them.
    public var geometry: [GeometryWrite]
    public var counters: PassCounters
}

/// Evaluates a view tree, lays it out, paints it and encodes the frame, reusing the work of the
/// previous pass. A value type with no I/O: the caller decides which task runs it and where the frame
/// goes.
public struct RenderPipeline: Sendable {
    private let rootView: any TUIView
    private var root: ViewNode?
    private var rootBox: LayoutBox?
    private var engine = LayoutEngine()
    private var nextSerial = 0
    private var passNumber: UInt64 = 0
    /// The buffer the terminal shows.
    private var shown: CellBuffer?

    /// The pass between `begin(_:)` and `finish()`.
    private var current: Pass?

    private struct Pass: Sendable {
        var input: RenderInput
        var store: SlotStore
        var counters = PassCounters()
    }

    /// A lazy list may ask for more rows after it was laid out. This bounds the rounds of one pass; a
    /// list that still wants rows gets them in the next pass.
    private static let maxWindowRounds = 4

    public init(root: any TUIView) {
        rootView = root
    }

    /// Renders one frame. The same as `begin(_:)` followed by `finish()`.
    public mutating func render(_ input: RenderInput) -> RenderOutput {
        begin(input)
        return finish()
    }

    /// Starts a pass: brings the view tree up to date with the input. No text is shaped yet.
    public mutating func begin(_ input: RenderInput) {
        engine.resetCounters()
        var store = input.store
        _ = store.takeDirty()
        var forced = engine.scroll.demands
        engine.scroll.demands = []
        for command in input.scrolls {
            engine.scroll.motions[command.target, default: []].append(command.motion)
            forced.insert(command.target)
        }
        var started = Pass(input: input, store: store)
        started.counters.evaluatedSubtrees = resolve(store, dirty: input.dirty, forced: forced)
        current = started
    }

    /// The texts `finish()` would have to shape, found by a dry run of the layout on a copy. The caller
    /// may shape them on other tasks and hand the results to `supply(_:)`. Whatever is missing when
    /// `finish()` runs is shaped there.
    public func textRequests() -> [TextShapeRequest] {
        guard var dry = current else { return [] }
        var probe = self
        probe.engine.texts.deferred = []
        probe.settle(&dry)
        var seen: Set<TextShapeRequest> = []
        return (probe.engine.texts.deferred ?? []).filter { seen.insert($0).inserted }
    }

    public mutating func supply(_ texts: [SuppliedText]) {
        for text in texts {
            engine.texts.insert(text.shaped, for: text.request)
        }
    }

    /// Ends the pass started by `begin(_:)`: lays out, paints and encodes the frame.
    public mutating func finish() -> RenderOutput {
        guard var pass = current else {
            let buffer = shown ?? CellBuffer(size: .zero)
            return RenderOutput(
                frame: .empty, buffer: buffer, interaction: InteractionMap(), geometry: [], counters: PassCounters()
            )
        }
        current = nil
        settle(&pass)
        var painter = paint(size: pass.input.size, focus: pass.input.focus)
        // A view may depend on its own rectangle. Its slot is written once and the tree is evaluated a
        // second time. Whatever the second layout reports is not written back, so two layouts that keep
        // disagreeing cannot loop.
        let writes = painter.geometry.filter { pass.store.set($0.slot, to: $0.rect) }
        if !writes.isEmpty {
            pass.counters.evaluatedSubtrees += resolve(pass.store, dirty: pass.store.takeDirty(), forced: [])
            settle(&pass)
            painter = paint(size: pass.input.size, focus: pass.input.focus)
        }
        engine.scroll.motions = [:]
        let frame = ANSIDiffEncoder.encode(previous: shown, next: painter.buffer)
        shown = painter.buffer
        var counters = pass.counters
        counters.shapedTexts = engine.texts.misses
        counters.reusedCachedTextLayouts = engine.texts.hits
        counters.layoutVisits = engine.visits
        counters.dirtyCells = frame.dirtyCells
        let interaction = root.map { InteractionMap(root: $0, painter: painter) } ?? InteractionMap()
        return RenderOutput(
            frame: frame, buffer: painter.buffer, interaction: interaction, geometry: writes, counters: counters
        )
    }

    /// The scroll state of the scroll view or list with this identity after the last pass.
    public func scrollInfo(of serial: Int) -> ScrollInfo? {
        engine.scroll.states[serial]?.info
    }

    /// Makes the next frame a full repaint, for example after the terminal was cleared by someone else.
    public mutating func invalidateScreen() {
        shown = nil
    }

    /// The evaluated tree, one node per line, with the rectangle each node was given.
    public func treeDump() -> String {
        guard let root else { return "" }
        var lines: [String] = []
        dump(root, box: rootBox, origin: .zero, depth: 0, into: &lines)
        return lines.joined(separator: "\n")
    }

    /// Lays out the tree, and evaluates lazy lists again until they have views for the rows they show.
    private mutating func settle(_ pass: inout Pass) {
        layoutRoot(size: pass.input.size)
        var rounds = 0
        while !engine.scroll.demands.isEmpty, rounds < Self.maxWindowRounds {
            rounds += 1
            let forced = engine.scroll.demands
            engine.scroll.demands = []
            pass.counters.evaluatedSubtrees += resolve(pass.store, dirty: SlotMask(), forced: forced)
            layoutRoot(size: pass.input.size)
        }
    }

    private mutating func resolve(_ store: SlotStore, dirty: SlotMask, forced: Set<Int>) -> Int {
        passNumber += 1
        var resolver = Resolver(store: store, dirty: dirty, passStamp: passNumber, nextSerial: nextSerial)
        resolver.forced = forced
        resolver.hints = engine.scroll.hints
        if var tree = root {
            root = nil
            _ = resolver.update(&tree)
            root = tree
        } else {
            let view = rootView
            let spec = PassthroughSpec(name: "root", axis: .vertical)
            root = resolver.node(spec, ResolveContext()) { resolver, context in
                resolver.resolve(view, context)
            }
        }
        nextSerial = resolver.nextSerial
        engine.retire(resolver.retired)
        return resolver.evaluated
    }

    private mutating func layoutRoot(size: CellSize) {
        rootBox = root.map { engine.layout($0, ProposedCellSize(size)) }
    }

    private func paint(size: CellSize, focus: Int?) -> Painter {
        var painter = Painter(size: size, focus: focus)
        if let rootBox {
            painter.paint(rootBox, at: .zero, clip: CellRect(origin: .zero, size: size))
        }
        return painter
    }

    private func dump(_ node: ViewNode, box: LayoutBox?, origin: CellPoint, depth: Int, into lines: inout [String]) {
        var line = String(repeating: "  ", count: depth) + node.spec.label
        if let id = node.traits.explicitID { line += " #\(id)" }
        if !node.style.isPlain { line += " [\(node.style.dumpDescription)]" }
        if let box {
            line += " @\(origin.col),\(origin.row) \(box.size.cols)x\(box.size.rows)"
        } else {
            line += " (not placed)"
        }
        lines.append(line)
        for (index, child) in node.children.enumerated() {
            let placed = box.flatMap { Self.placed(child.serial, in: $0, hint: index) }
            let childOrigin = placed.map { origin.offset(by: $0.origin) } ?? origin
            dump(child, box: placed?.box, origin: childOrigin, depth: depth + 1, into: &lines)
        }
    }

    private static func placed(_ serial: Int, in box: LayoutBox, hint: Int) -> PlacedBox? {
        if box.children.indices.contains(hint), box.children[hint].box.serial == serial {
            return box.children[hint]
        }
        return box.children.first { $0.box.serial == serial }
    }
}
