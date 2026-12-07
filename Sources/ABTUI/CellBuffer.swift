/// One terminal cell.
public struct Cell: Sendable, Equatable {
    public static let blank = Self()

    public var grapheme: Character = " "
    /// Columns the grapheme occupies: 1 or 2. A continuation cell has width 0.
    public var width: UInt8 = 1
    public var style = TUIStyle.plain
    /// True for the right half of a two-column grapheme. The grapheme itself is in the cell to the left.
    public var isContinuation = false

    public init(
        grapheme: Character = " ", width: UInt8 = 1, style: TUIStyle = .plain, isContinuation: Bool = false
    ) {
        self.grapheme = grapheme
        self.width = width
        self.style = style
        self.isContinuation = isContinuation
    }
}

/// A fixed grid of cells: what one frame shows.
///
/// A two-column grapheme is stored as a lead cell and a continuation cell, and the two always stay
/// together. Writing over one half blanks the other, and a wide grapheme that does not fit inside the
/// clip rectangle is replaced by a space, so no half glyph is ever left on screen.
public struct CellBuffer: Sendable, Equatable {
    public let size: CellSize
    public private(set) var cells: [Cell]

    public init(size: CellSize) {
        let clamped = CellSize(cols: max(0, size.cols), rows: max(0, size.rows))
        self.size = clamped
        cells = Array(repeating: .blank, count: clamped.cols * clamped.rows)
    }

    public var bounds: CellRect { CellRect(origin: .zero, size: size) }

    public subscript(col col: Int, row row: Int) -> Cell {
        cells[row * size.cols + col]
    }

    /// Writes one grapheme at `point` if it lies inside `clip`.
    public mutating func put(
        _ grapheme: Character, width: Int, at point: CellPoint, style: TUIStyle, clip: CellRect
    ) {
        let area = clip.intersection(bounds)
        guard width > 0, area.contains(point) else { return }
        let index = point.row * size.cols + point.col
        let fitsWide = width == 2 && point.col + 1 < area.endCol
        release(index)
        guard fitsWide else {
            // A wide grapheme cut by the clip edge would show as half a glyph. A space takes its place.
            cells[index] = Cell(grapheme: width == 2 ? " " : grapheme, width: 1, style: style)
            return
        }
        release(index + 1)
        cells[index] = Cell(grapheme: grapheme, width: 2, style: style)
        cells[index + 1] = Cell(grapheme: " ", width: 0, style: style, isContinuation: true)
    }

    /// Fills the part of `rect` inside `clip` with one single-column grapheme.
    public mutating func fill(_ rect: CellRect, with grapheme: Character = " ", style: TUIStyle, clip: CellRect) {
        let area = rect.intersection(clip).intersection(bounds)
        guard !area.isEmpty else { return }
        for row in area.origin.row..<area.endRow {
            for col in area.origin.col..<area.endCol {
                put(grapheme, width: 1, at: CellPoint(col: col, row: row), style: style, clip: area)
            }
        }
    }

    /// The text of each row. Trailing blanks are removed unless `keepTrailingSpaces` is set.
    public func plainLines(keepTrailingSpaces: Bool = false) -> [String] {
        (0..<size.rows).map { row in
            var line = ""
            for col in 0..<size.cols {
                let cell = self[col: col, row: row]
                if !cell.isContinuation { line.append(cell.grapheme) }
            }
            if keepTrailingSpaces { return line }
            while line.last == " " {
                line.removeLast()
            }
            return line
        }
    }

    /// Before a cell is overwritten, blanks the other half of a wide grapheme it belongs to.
    private mutating func release(_ index: Int) {
        let cell = cells[index]
        if cell.isContinuation, index > 0 {
            cells[index - 1] = Cell(style: cells[index - 1].style)
        } else if cell.width == 2, index + 1 < cells.count {
            cells[index + 1] = Cell(style: cells[index + 1].style)
        }
    }
}
