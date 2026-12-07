/// A size in terminal cells.
public struct CellSize: Sendable, Hashable {
    public static let zero = Self(cols: 0, rows: 0)

    public var cols: Int
    public var rows: Int

    public init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
    }
}

/// A cell position. Column 0, row 0 is the top-left cell.
public struct CellPoint: Sendable, Hashable {
    public static let zero = Self(col: 0, row: 0)

    public var col: Int
    public var row: Int

    public init(col: Int, row: Int) {
        self.col = col
        self.row = row
    }

    func offset(by other: Self) -> Self {
        Self(col: col + other.col, row: row + other.row)
    }
}

public struct CellRect: Sendable, Hashable {
    public static let zero = Self(origin: .zero, size: .zero)

    public var origin: CellPoint
    public var size: CellSize

    public init(origin: CellPoint, size: CellSize) {
        self.origin = origin
        self.size = size
    }

    public init(col: Int, row: Int, cols: Int, rows: Int) {
        self.init(origin: CellPoint(col: col, row: row), size: CellSize(cols: cols, rows: rows))
    }

    /// The first column right of the rectangle.
    public var endCol: Int { origin.col + size.cols }
    /// The first row below the rectangle.
    public var endRow: Int { origin.row + size.rows }
    public var isEmpty: Bool { size.cols <= 0 || size.rows <= 0 }

    public func contains(_ point: CellPoint) -> Bool {
        point.col >= origin.col && point.col < endCol && point.row >= origin.row && point.row < endRow
    }

    /// The shared area, or an empty rectangle when the two do not overlap.
    public func intersection(_ other: Self) -> Self {
        let col = max(origin.col, other.origin.col)
        let row = max(origin.row, other.origin.row)
        let cols = min(endCol, other.endCol) - col
        let rows = min(endRow, other.endRow) - row
        return Self(col: col, row: row, cols: max(0, cols), rows: max(0, rows))
    }
}

/// The space a parent offers a child. `nil` on an axis means "take what you need".
public struct ProposedCellSize: Sendable, Hashable {
    public static let unspecified = Self(cols: nil, rows: nil)

    public var cols: Int?
    public var rows: Int?

    public init(cols: Int?, rows: Int?) {
        self.cols = cols
        self.rows = rows
    }

    public init(_ size: CellSize) {
        self.init(cols: size.cols, rows: size.rows)
    }
}

public enum Axis: Sendable, Equatable {
    case horizontal
    case vertical

    var cross: Self { self == .horizontal ? .vertical : .horizontal }
}

public enum HorizontalAlignment: Sendable, Equatable {
    case leading
    case center
    case trailing
}

public enum VerticalAlignment: Sendable, Equatable {
    case top
    case center
    case bottom
}

public struct Alignment: Sendable, Equatable {
    public static let topLeading = Self(horizontal: .leading, vertical: .top)
    public static let top = Self(horizontal: .center, vertical: .top)
    public static let topTrailing = Self(horizontal: .trailing, vertical: .top)
    public static let leading = Self(horizontal: .leading, vertical: .center)
    public static let center = Self(horizontal: .center, vertical: .center)
    public static let trailing = Self(horizontal: .trailing, vertical: .center)
    public static let bottomLeading = Self(horizontal: .leading, vertical: .bottom)
    public static let bottom = Self(horizontal: .center, vertical: .bottom)
    public static let bottomTrailing = Self(horizontal: .trailing, vertical: .bottom)

    public var horizontal: HorizontalAlignment
    public var vertical: VerticalAlignment

    public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    /// Where a box of `size` starts inside a container of `bounds`.
    func origin(of size: CellSize, in bounds: CellSize) -> CellPoint {
        CellPoint(
            col: horizontal.offset(of: size.cols, in: bounds.cols),
            row: vertical.offset(of: size.rows, in: bounds.rows)
        )
    }
}

public struct EdgeInsets: Sendable, Equatable {
    public var top: Int
    public var leading: Int
    public var bottom: Int
    public var trailing: Int

    public init(top: Int = 0, leading: Int = 0, bottom: Int = 0, trailing: Int = 0) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public init(all length: Int) {
        self.init(top: length, leading: length, bottom: length, trailing: length)
    }

    var horizontal: Int { leading + trailing }
    var vertical: Int { top + bottom }
}

extension HorizontalAlignment {
    func offset(of length: Int, in available: Int) -> Int {
        let free = max(0, available - length)
        switch self {
        case .leading: return 0
        case .center: return free / 2
        case .trailing: return free
        }
    }
}

extension VerticalAlignment {
    func offset(of length: Int, in available: Int) -> Int {
        let free = max(0, available - length)
        switch self {
        case .top: return 0
        case .center: return free / 2
        case .bottom: return free
        }
    }
}

extension CellSize {
    init(main: Int, cross: Int, axis: Axis) {
        self = axis == .horizontal ? Self(cols: main, rows: cross) : Self(cols: cross, rows: main)
    }

    func main(_ axis: Axis) -> Int { axis == .horizontal ? cols : rows }
    func cross(_ axis: Axis) -> Int { axis == .horizontal ? rows : cols }
}

extension CellPoint {
    init(main: Int, cross: Int, axis: Axis) {
        self = axis == .horizontal ? Self(col: main, row: cross) : Self(col: cross, row: main)
    }
}

extension ProposedCellSize {
    init(main: Int?, cross: Int?, axis: Axis) {
        self = axis == .horizontal ? Self(cols: main, rows: cross) : Self(cols: cross, rows: main)
    }

    func main(_ axis: Axis) -> Int? { axis == .horizontal ? cols : rows }
    func cross(_ axis: Axis) -> Int? { axis == .horizontal ? rows : cols }

    /// The proposal with `insets` removed on both axes, never below zero.
    func inset(by insets: EdgeInsets) -> Self {
        Self(
            cols: cols.map { max(0, $0 - insets.horizontal) },
            rows: rows.map { max(0, $0 - insets.vertical) }
        )
    }
}
