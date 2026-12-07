/// Which end of the content a scroll view holds on to.
public enum ScrollAnchor: Sendable, Equatable {
    /// The view starts at the top and stays where the user scrolled it.
    case top
    /// The view follows the bottom while content grows, until the user scrolls up. Scrolling back to
    /// the bottom makes it follow again.
    case bottom
}

public enum ScrollMotion: Sendable, Equatable {
    case rows(Int)
    /// Viewport heights, less one row so a line of context stays visible.
    case pages(Int)
    case top
    case bottom
}

/// A scroll request for one scroll view or list.
public struct ScrollCommand: Sendable, Equatable {
    /// Identity of the scrolling node in the view tree.
    public var target: Int
    public var motion: ScrollMotion

    public init(target: Int, motion: ScrollMotion) {
        self.target = target
        self.motion = motion
    }
}

/// A list row that is at least partly inside the viewport.
public struct VisibleRow: Sendable, Equatable {
    public var key: ItemKey
    public var index: Int
    /// Viewport row of the top of the row. Negative when the row starts above the viewport.
    public var row: Int
    public var rows: Int

    public init(key: ItemKey, index: Int, row: Int, rows: Int) {
        self.key = key
        self.index = index
        self.row = row
        self.rows = rows
    }
}

/// The scroll state of one scroll view or list after a layout, for tests and diagnostics.
public struct ScrollInfo: Sendable, Equatable {
    public var offset: Int
    public var isPinned: Bool
    public var contentRows: Int
    public var viewportRows: Int
    public var visibleRows: [VisibleRow]
    /// The row the last layout kept still.
    public var anchor: ItemKey?
    /// True when keeping the anchor still would have scrolled past an end of the content.
    public var wasClamped: Bool
    /// Rows of a lazy list that currently have views.
    public var realizedRows: Int

    public var maxOffset: Int { max(0, contentRows - viewportRows) }
}

struct ScrollState: Sendable, Equatable {
    var offset = 0
    var isPinned: Bool
    var contentRows = 0
    var viewportRows = 0
    var visible: [VisibleRow] = []
    /// Revision of the list `visible` was computed for.
    var revision: UInt64 = 0
    var anchor: ItemKey?
    var wasClamped = false
    var realizedRows = 0

    var info: ScrollInfo {
        ScrollInfo(
            offset: offset, isPinned: isPinned, contentRows: contentRows, viewportRows: viewportRows,
            visibleRows: visible, anchor: anchor, wasClamped: wasClamped, realizedRows: realizedRows
        )
    }
}

/// Scroll state the layout engine keeps between passes, by node identity.
struct ScrollStore: Sendable {
    var states: [Int: ScrollState] = [:]
    /// Motions waiting for the next layout of their target.
    var motions: [Int: [ScrollMotion]] = [:]
    /// Lists whose viewport reached rows that have no views yet.
    var demands: Set<Int> = []
    var hints: [Int: ListWindowHint] = [:]
    /// Counts the changes of `states`. Cached layouts that hold scrolling content carry the value they
    /// were computed at.
    private(set) var epoch: UInt64 = 0

    mutating func commit(_ state: ScrollState, for serial: Int) {
        guard states[serial] != state else { return }
        states[serial] = state
        epoch += 1
    }

    mutating func takeMotions(for serial: Int) -> [ScrollMotion] {
        motions.removeValue(forKey: serial) ?? []
    }

    mutating func retire(_ serial: Int) {
        states[serial] = nil
        motions[serial] = nil
        hints[serial] = nil
        demands.remove(serial)
    }
}

/// Where a scroll region stood and what the user asked of it, before its new content is known.
struct ScrollSettling {
    struct Settlement: Equatable {
        var offset: Int
        var isPinned: Bool
        var wasClamped: Bool
    }

    /// The offset that keeps the anchor row still, or the previous offset.
    var offset: Int
    var isPinned: Bool
    var anchor: ScrollAnchor
    var motions: [ScrollMotion]

    /// The offset for content of `content` rows in a viewport of `viewport` rows.
    func settle(content: Int, viewport: Int) -> Settlement {
        let maxOffset = max(0, content - viewport)
        let wasClamped = !isPinned && (offset < 0 || offset > maxOffset)
        var next = isPinned ? maxOffset : min(max(offset, 0), maxOffset)
        for motion in motions {
            switch motion {
            case .rows(let rows): next += rows
            case .pages(let pages): next += pages * max(1, viewport - 1)
            case .top: next = 0
            case .bottom: next = maxOffset
            }
            next = min(max(next, 0), maxOffset)
        }
        return Settlement(offset: next, isPinned: anchor == .bottom && next >= maxOffset, wasClamped: wasClamped)
    }
}

/// A viewport onto content taller than itself.
///
/// The view takes the space it is offered. When its content is a single `List`, the list scrolls and
/// realizes rows lazily and this view only passes its anchor on.
public struct ScrollView<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let anchor: ScrollAnchor
    let content: Content

    public init(anchor: ScrollAnchor = .top, @TUIBuilder content: () -> Content) {
        self.anchor = anchor
        self.content = content()
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        var scrolling = context
        scrolling.scrollAnchor = anchor
        return [resolver.node(ScrollSpec(anchor: anchor), scrolling) { resolver, context in
            resolver.resolve(content, context)
        }]
    }
}

struct ScrollSpec: StatefulNodeSpec, Equatable {
    var anchor: ScrollAnchor

    var label: String { "scroll anchor=\(anchor)" }

    func intrinsicGrow(along _: Axis) -> Int { 1 }

    func minimumCols(_: ViewNode, _: inout LayoutEngine) -> Int { 0 }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        var box = LayoutBox(node, size: CellSize(cols: proposal.cols ?? 0, rows: proposal.rows ?? 0))
        box.isPatchable = false
        if Self.holdsLazyList(node) {
            let content = engine.content(of: node, proposal)
            box.size = content.size
            box.children = content.placed
            return box
        }
        // Without a height there is no viewport yet. The stack that asked will come back with one.
        guard let cols = proposal.cols, let rows = proposal.rows else { return box }
        let content = engine.content(of: node, ProposedCellSize(cols: cols, rows: nil))
        var state = engine.scroll.states[node.serial] ?? ScrollState(isPinned: anchor == .bottom)
        let settled = ScrollSettling(
            offset: state.offset, isPinned: state.isPinned, anchor: anchor,
            motions: engine.scroll.takeMotions(for: node.serial)
        )
        .settle(content: content.size.rows, viewport: rows)
        state.offset = settled.offset
        state.isPinned = settled.isPinned
        state.wasClamped = settled.wasClamped
        state.contentRows = content.size.rows
        state.viewportRows = rows
        engine.scroll.commit(state, for: node.serial)
        box.children = content.placed.offset(by: CellPoint(col: 0, row: -settled.offset))
        box.clips = true
        box.isScrollRegion = true
        return box
    }

    /// True when the only content, looking through transparent nodes, is a lazy list.
    static func holdsLazyList(_ node: ViewNode) -> Bool {
        guard node.children.count == 1, let child = node.children.first else { return false }
        if child.spec is any LazyListSpec { return true }
        return child.spec.isTransparent && holdsLazyList(child)
    }
}

/// Marks the node of a lazy list.
protocol LazyListSpec: StatefulNodeSpec {}
