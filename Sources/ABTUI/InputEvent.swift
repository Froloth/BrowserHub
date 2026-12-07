/// A key press after terminal decoding.
public enum TUIKey: Sendable, Equatable {
    case character(Character)
    case enter
    case tab
    case backtab
    case escape
    case backspace
    case delete
    case up
    case down
    case left
    case right
    case home
    case end
    case pageUp
    case pageDown
    /// A letter pressed with Control, in lower case: `.control("c")` for Ctrl+C.
    case control(Character)
}

public struct TUIMouseEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case press
        case release
        case wheelUp
        case wheelDown
    }

    public var kind: Kind
    /// The cell under the pointer, zero-based.
    public var position: CellPoint

    public init(kind: Kind, position: CellPoint) {
        self.kind = kind
        self.position = position
    }
}

/// Everything a screen reacts to.
public enum TUIEvent: Sendable, Equatable {
    case key(TUIKey)
    case mouse(TUIMouseEvent)
    case resize(CellSize)
}
