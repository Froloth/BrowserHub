struct ZStackSpec: NodeSpec, Equatable {
    var alignment: Alignment

    var label: String { "zstack" }
    var childAxis: Axis? { .vertical }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let boxes = node.children.map { engine.measure($0, proposal) }
        let size = boxes.reduce(CellSize.zero) { size, box in
            CellSize(cols: max(size.cols, box.size.cols), rows: max(size.rows, box.size.rows))
        }
        var box = LayoutBox(node, size: size)
        box.children = boxes.map { child in
            PlacedBox(origin: alignment.origin(of: child.size, in: size), proposal: proposal, box: child)
        }
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        StackFlow(axis: .vertical).minimumCols(node.children, &engine)
    }
}

struct GridSpec: NodeSpec, Equatable {
    var columns: Int
    var spacing: Int
    var rowSpacing: Int

    var label: String { "grid columns=\(columns)" }
    var childAxis: Axis? { .vertical }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let widths = columnWidths(node.children, proposal.cols, &engine)
        var box = LayoutBox(node)
        var row = 0
        var start = 0
        while start < node.children.count {
            let cells = Array(node.children[start..<min(start + columns, node.children.count)])
            var col = 0
            var height = 0
            for (index, child) in cells.enumerated() {
                let cellProposal = ProposedCellSize(cols: widths[index], rows: nil)
                let cell = engine.measure(child, cellProposal)
                let origin = CellPoint(col: col, row: row)
                box.children.append(PlacedBox(origin: origin, proposal: cellProposal, box: cell))
                col += widths[index] + spacing
                height = max(height, cell.size.rows)
            }
            row += height + rowSpacing
            start += columns
        }
        let cols = widths.reduce(0, +) + spacing * (columns - 1)
        box.size = CellSize(cols: cols, rows: max(0, row - rowSpacing))
        return box
    }

    func minimumCols(_: ViewNode, _: inout LayoutEngine) -> Int {
        columns + spacing * (columns - 1)
    }

    /// Equal shares of the offered width, or each column as wide as its widest cell when no width is
    /// offered.
    private func columnWidths(_ children: [ViewNode], _ cols: Int?, _ engine: inout LayoutEngine) -> [Int] {
        if let cols {
            let available = max(0, cols - spacing * (columns - 1))
            return (0..<columns).map { available / columns + ($0 < available % columns ? 1 : 0) }
        }
        var widths = Array(repeating: 0, count: columns)
        for (index, child) in children.enumerated() {
            let ideal = engine.measure(child, .unspecified).size.cols
            widths[index % columns] = max(widths[index % columns], ideal)
        }
        return widths
    }
}

struct ThatFitsSpec: NodeSpec, Equatable {
    var label: String { "view-that-fits" }
    var childAxis: Axis? { .vertical }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        var box = LayoutBox(node)
        // Only the chosen child is placed, so the box cannot be patched child by child.
        box.isPatchable = false
        box.clips = true
        let chosen = node.children.first { child in
            let ideal = engine.measure(child, .unspecified).size
            return ideal.cols <= proposal.cols ?? Int.max && ideal.rows <= proposal.rows ?? Int.max
        }
        guard let child = chosen ?? node.children.last else { return box }
        let fitted = engine.measure(child, proposal)
        box.size = fitted.size
        box.children = [PlacedBox(origin: .zero, proposal: proposal, box: fitted)]
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        node.children.map { $0.spec.minimumCols($0, &engine) }.min() ?? 0
    }
}
