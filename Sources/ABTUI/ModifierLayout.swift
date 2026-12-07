struct PaddingSpec: NodeSpec, Equatable {
    var insets: EdgeInsets

    var label: String { "padding \(insets.top),\(insets.leading),\(insets.bottom),\(insets.trailing)" }
    var isTransparent: Bool { true }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let content = engine.content(of: node, proposal.inset(by: insets))
        let size = CellSize(
            cols: content.size.cols + insets.horizontal, rows: content.size.rows + insets.vertical)
        var box = LayoutBox(node, size: size)
        box.children = content.placed.offset(by: CellPoint(col: insets.leading, row: insets.top))
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        StackFlow(axis: .vertical).minimumCols(node.children, &engine) + insets.horizontal
    }
}

struct BorderSpec: NodeSpec, Equatable {
    var border: BorderStyle

    var label: String { "border" }
    var isTransparent: Bool { true }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let content = engine.content(of: node, proposal.inset(by: EdgeInsets(all: 1)))
        var box = LayoutBox(node, size: CellSize(cols: content.size.cols + 2, rows: content.size.rows + 2))
        box.children = content.placed.offset(by: CellPoint(col: 1, row: 1))
        box.decoration = .border(border)
        box.clips = true
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        StackFlow(axis: .vertical).minimumCols(node.children, &engine) + 2
    }
}

struct BackgroundSpec: NodeSpec, Equatable {
    var label: String { "background" }
    var isTransparent: Bool { true }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let content = engine.content(of: node, proposal)
        var box = LayoutBox(node, size: content.size)
        box.children = content.placed
        box.decoration = .fill
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        StackFlow(axis: .vertical).minimumCols(node.children, &engine)
    }
}

/// Reports the rectangle of its content to a slot.
struct GeometrySpec: NodeSpec, Equatable {
    var slot: SlotID<CellRect>

    var label: String { "geometry" }
    var isTransparent: Bool { true }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let content = engine.content(of: node, proposal)
        var box = LayoutBox(node, size: content.size)
        box.children = content.placed
        box.geometry = slot
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        StackFlow(axis: .vertical).minimumCols(node.children, &engine)
    }
}

struct FrameSpec: NodeSpec, Equatable {
    /// The limits on one axis.
    struct Limit: Equatable {
        var fixed: Int?
        var minimum: Int?
        var maximum: Int?

        /// True when the frame takes all the space it is offered.
        var isGreedy: Bool { fixed == nil && maximum == Int.max }

        func proposal(_ offered: Int?) -> Int? {
            if let fixed { return fixed }
            guard let offered else { return nil }
            return min(max(offered, minimum ?? 0), maximum ?? Int.max)
        }

        func length(content: Int, offered: Int?) -> Int {
            if let fixed { return fixed }
            if isGreedy, let offered { return max(offered, minimum ?? 0) }
            return min(max(content, minimum ?? 0), maximum ?? Int.max)
        }
    }

    var cols: Limit
    var rows: Limit
    var alignment: Alignment

    var label: String { "frame" }
    var isTransparent: Bool { cols.fixed == nil && rows.fixed == nil }

    func intrinsicGrow(along axis: Axis) -> Int {
        (axis == .horizontal ? cols : rows).isGreedy ? 1 : 0
    }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let inner = ProposedCellSize(cols: cols.proposal(proposal.cols), rows: rows.proposal(proposal.rows))
        let content = engine.content(of: node, inner)
        let size = CellSize(
            cols: cols.length(content: content.size.cols, offered: proposal.cols),
            rows: rows.length(content: content.size.rows, offered: proposal.rows)
        )
        var box = LayoutBox(node, size: size)
        box.children = content.placed.offset(by: alignment.origin(of: content.size, in: size))
        box.clips = true
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        if let fixed = cols.fixed { return fixed }
        return max(cols.minimum ?? 0, StackFlow(axis: .vertical).minimumCols(node.children, &engine))
    }
}

extension [PlacedBox] {
    func offset(by delta: CellPoint) -> Self {
        map { PlacedBox(origin: $0.origin.offset(by: delta), proposal: $0.proposal, box: $0.box) }
    }
}
