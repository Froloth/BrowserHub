/// A rectangle the layout wants written to a slot.
public struct GeometryWrite: Sendable, Equatable {
    public var slot: SlotID<CellRect>
    public var rect: CellRect
}

/// Draws a tree of layout boxes into a cell buffer and collects where things ended up.
struct Painter {
    var buffer: CellBuffer
    /// Serial of the focused control, which is drawn highlighted.
    var focus: Int?
    /// Screen rectangles of the boxes that take input, by serial.
    var targets: [Int: CellRect] = [:]
    /// Screen rectangles of the boxes that scroll, by serial.
    var scrollRegions: [Int: CellRect] = [:]
    var geometry: [GeometryWrite] = []

    init(size: CellSize, focus: Int?) {
        buffer = CellBuffer(size: size)
        self.focus = focus
    }

    mutating func paint(_ box: LayoutBox, at origin: CellPoint, clip: CellRect) {
        let frame = CellRect(origin: origin, size: box.size)
        let visible = frame.intersection(clip)
        if box.isTarget, !visible.isEmpty {
            targets[box.serial] = visible
        }
        if box.isScrollRegion, !visible.isEmpty {
            scrollRegions[box.serial] = visible
        }
        if let slot = box.geometry {
            geometry.append(GeometryWrite(slot: slot, rect: frame))
        }
        decorate(box, frame: frame, clip: visible)
        let childClip = box.clips ? inner(of: box, frame: frame).intersection(clip) : clip
        guard !childClip.isEmpty else { return }
        for child in box.children {
            paint(child.box, at: origin.offset(by: child.origin), clip: childClip)
        }
    }

    private func inner(of box: LayoutBox, frame: CellRect) -> CellRect {
        guard case .border = box.decoration else { return frame }
        return CellRect(
            col: frame.origin.col + 1, row: frame.origin.row + 1,
            cols: max(0, frame.size.cols - 2), rows: max(0, frame.size.rows - 2)
        )
    }

    private mutating func decorate(_ box: LayoutBox, frame: CellRect, clip: CellRect) {
        guard !clip.isEmpty else { return }
        let isFocused = box.isTarget && box.serial == focus
        switch box.decoration {
        case .plain:
            break
        case .text(let shaped):
            let style = isFocused ? box.style.adding(.inverse) : box.style
            for (index, line) in shaped.lines.enumerated() {
                draw(line.text, at: CellPoint(col: frame.origin.col, row: frame.origin.row + index), style, clip)
            }
        case .field(let content):
            drawField(content, frame: frame, style: box.style, isFocused: isFocused, clip: clip)
        case .rule(let glyph):
            buffer.fill(frame, with: glyph, style: box.style, clip: clip)
        case .border(let border):
            drawBorder(border, frame: frame, style: box.style, clip: clip)
        case .fill:
            buffer.fill(frame, style: box.style, clip: clip)
        }
    }

    private mutating func draw(_ text: String, at origin: CellPoint, _ style: TUIStyle, _ clip: CellRect) {
        guard origin.row >= clip.origin.row, origin.row < clip.endRow else { return }
        var col = origin.col
        for grapheme in text {
            let width = GraphemeWidth.width(of: grapheme)
            if col >= clip.endCol { return }
            buffer.put(grapheme, width: width, at: CellPoint(col: col, row: origin.row), style: style, clip: clip)
            col += width
        }
    }

    private mutating func drawField(
        _ content: FieldContent, frame: CellRect, style: TUIStyle, isFocused: Bool, clip: CellRect
    ) {
        let base = style.adding(.underline)
        buffer.fill(frame, style: base, clip: clip)
        draw(content.text, at: frame.origin, content.isPlaceholder ? base.adding(.dim) : base, clip)
        guard isFocused else { return }
        // The insertion point: after the text, or on the first cell while the placeholder shows.
        let col = frame.origin.col + (content.isPlaceholder ? 0 : content.cols)
        let cursor = CellPoint(col: min(col, frame.endCol - 1), row: frame.origin.row)
        let under = content.isPlaceholder ? content.text.first ?? " " : " "
        let glyph: Character = GraphemeWidth.width(of: under) == 1 ? under : " "
        buffer.put(glyph, width: 1, at: cursor, style: base.adding(.inverse), clip: clip)
    }

    private mutating func drawBorder(_ border: BorderStyle, frame: CellRect, style: TUIStyle, clip: CellRect) {
        guard frame.size.cols >= 2, frame.size.rows >= 2 else { return }
        let glyphs = border.glyphs
        let left = frame.origin.col
        let right = frame.endCol - 1
        let top = frame.origin.row
        let bottom = frame.endRow - 1
        let width = frame.size.cols - 2
        let height = frame.size.rows - 2
        for row in [top, bottom] {
            let edge = CellRect(col: left + 1, row: row, cols: width, rows: 1)
            buffer.fill(edge, with: glyphs[4], style: style, clip: clip)
        }
        for col in [left, right] {
            let edge = CellRect(col: col, row: top + 1, cols: 1, rows: height)
            buffer.fill(edge, with: glyphs[5], style: style, clip: clip)
        }
        let corners = [(left, top), (right, top), (left, bottom), (right, bottom)]
        for (index, corner) in corners.enumerated() {
            let point = CellPoint(col: corner.0, row: corner.1)
            buffer.put(glyphs[index], width: 1, at: point, style: style, clip: clip)
        }
    }
}
