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

    public init(store: SlotStore, dirty: SlotMask, size: CellSize, focus: Int? = nil) {
        self.store = store
        self.dirty = dirty
        self.size = size
        self.focus = focus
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
    private var pass: UInt64 = 0
    /// The buffer the terminal shows.
    private var shown: CellBuffer?

    public init(root: any TUIView) {
        rootView = root
    }

    public mutating func render(_ input: RenderInput) -> RenderOutput {
        engine.resetCounters()
        var counters = PassCounters()
        var store = input.store
        _ = store.takeDirty()
        counters.evaluatedSubtrees += resolve(store, dirty: input.dirty)
        var painter = paint(size: input.size, focus: input.focus)
        // A view may depend on its own rectangle. Its slot is written once and the tree is evaluated a
        // second time. Whatever the second layout reports is not written back, so two layouts that keep
        // disagreeing cannot loop.
        let writes = painter.geometry.filter { store.set($0.slot, to: $0.rect) }
        if !writes.isEmpty {
            counters.evaluatedSubtrees += resolve(store, dirty: store.takeDirty())
            painter = paint(size: input.size, focus: input.focus)
        }
        let frame = ANSIDiffEncoder.encode(previous: shown, next: painter.buffer)
        shown = painter.buffer
        counters.shapedTexts = engine.texts.misses
        counters.reusedCachedTextLayouts = engine.texts.hits
        counters.layoutVisits = engine.visits
        counters.dirtyCells = frame.dirtyCells
        let interaction = root.map { InteractionMap(root: $0, rects: painter.targets) } ?? InteractionMap()
        return RenderOutput(
            frame: frame, buffer: painter.buffer, interaction: interaction, geometry: writes, counters: counters
        )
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

    private mutating func resolve(_ store: SlotStore, dirty: SlotMask) -> Int {
        pass += 1
        var resolver = Resolver(store: store, dirty: dirty, passStamp: pass, nextSerial: nextSerial)
        if var current = root {
            root = nil
            _ = resolver.update(&current)
            root = current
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

    private mutating func paint(size: CellSize, focus: Int?) -> Painter {
        var painter = Painter(size: size, focus: focus)
        guard let root else { return painter }
        let box = engine.layout(root, ProposedCellSize(size))
        rootBox = box
        painter.paint(box, at: .zero, clip: CellRect(origin: .zero, size: size))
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
