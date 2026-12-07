struct TextSpec: NodeSpec, Equatable {
    var text: String
    var lineLimit: Int

    var label: String { "text \(text.debugDescription)" }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        var box = LayoutBox(node)
        if proposal.cols == 0 { return box }
        let width = proposal.cols ?? TextShaper.unbounded
        let shaped = engine.texts.shape(TextShapeRequest(text: text, maxWidth: width, lineLimit: lineLimit))
        box.size = CellSize(cols: shaped.usedCols, rows: shaped.lines.count)
        box.decoration = .text(shaped)
        return box
    }

    func minimumCols(_: ViewNode, _: inout LayoutEngine) -> Int {
        text.isEmpty ? 0 : 1
    }
}

/// A text input. `display` is what the field shows: the typed text, or one mask character per typed
/// grapheme for a secure field. The node never holds secret text.
struct FieldSpec: NodeSpec, Equatable {
    var display: String
    var placeholder: String
    var isSecure: Bool

    var label: String {
        "\(isSecure ? "secure-field" : "text-field") \(display.debugDescription)"
    }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _: inout LayoutEngine) -> LayoutBox {
        let shown = display.isEmpty ? placeholder : display
        // One column stays free for the cursor.
        let cols = max(1, proposal.cols ?? GraphemeWidth.width(of: shown) + 1)
        let visible = Self.tail(of: shown, fitting: cols - 1)
        var box = LayoutBox(node, size: CellSize(cols: cols, rows: 1))
        box.decoration = .field(FieldContent(text: visible.text, cols: visible.cols, isPlaceholder: display.isEmpty))
        box.isTarget = true
        return box
    }

    func minimumCols(_: ViewNode, _: inout LayoutEngine) -> Int { 1 }

    /// The end of `text` that fits `cols` columns, so the insertion point stays visible.
    static func tail(of text: String, fitting cols: Int) -> ShapedLine {
        var kept: [Character] = []
        var used = 0
        for grapheme in text.reversed() {
            let width = GraphemeWidth.width(of: grapheme)
            if width == 0 { continue }
            if used + width > cols { break }
            kept.append(grapheme)
            used += width
        }
        return ShapedLine(text: String(kept.reversed()), cols: used)
    }
}

struct ButtonSpec: NodeSpec, Equatable {
    var title: String

    var label: String { "button \(title.debugDescription)" }

    func layout(_ node: ViewNode, _: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let shaped = engine.texts.shape(TextShapeRequest(text: "[ \(title) ]", lineLimit: 1))
        var box = LayoutBox(node, size: CellSize(cols: shaped.usedCols, rows: 1))
        box.decoration = .text(shaped)
        box.isTarget = true
        return box
    }
}

struct SpacerSpec: NodeSpec, Equatable {
    var axis: Axis
    var minLength: Int

    var label: String { "spacer" }

    func intrinsicGrow(along axis: Axis) -> Int {
        axis == self.axis ? 1 : 0
    }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _: inout LayoutEngine) -> LayoutBox {
        let length = max(minLength, proposal.main(axis) ?? minLength)
        return LayoutBox(node, size: CellSize(main: length, cross: 0, axis: axis))
    }

    func minimumCols(_: ViewNode, _: inout LayoutEngine) -> Int {
        axis == .horizontal ? minLength : 0
    }
}

/// A line that fills the length it is offered along `axis`.
struct RuleSpec: NodeSpec, Equatable {
    var axis: Axis

    var label: String { axis == .horizontal ? "divider horizontal" : "divider vertical" }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _: inout LayoutEngine) -> LayoutBox {
        let length = max(1, proposal.main(axis) ?? 1)
        var box = LayoutBox(node, size: CellSize(main: length, cross: 1, axis: axis))
        box.decoration = .rule(axis == .horizontal ? "─" : "│")
        return box
    }
}
