public import ABCore
public import TerminalUI

/// Something the person at the TUI asked for that needs the daemon. The views only say what is wanted;
/// the command that owns the daemon connection does it and writes the outcome back into the store.
public enum BrowserTUIIntent: Sendable, Equatable {
    /// Read tabs, lease and snapshot again.
    case refresh
    case takeover
    case handback
    case click(ref: Int)
    /// Replace the content of an element. The text stays inside `Redacted` until the daemon has it.
    case fill(ref: Int, text: Redacted<String>)
    /// Type into an element key by key.
    case type(ref: Int, text: Redacted<String>)
    case press(key: String, ref: Int?)
    /// Choose options of a select by value or label.
    case select(ref: Int, values: [String])
    case navigate(PageURL)
    case back
    case forward
    case reload
    case switchTab(TabID)
    /// Open a tab, on `url` or on a blank page, and make it active.
    case newTab(url: PageURL?)
    /// Close a tab, or the active one when nil. The daemon refuses to close the last tab of a session.
    case closeTab(TabID?)
    case setMode(BrowserTUIMode)
    /// The cells the pixel pane has for the picture, so frames are asked for at a fitting size.
    case pixelViewport(cols: Int, rows: Int)
    /// A left click at a viewport point in CSS pixels.
    case pointerClick(x: Double, y: Double)
    /// A wheel turn at a viewport point in CSS pixels.
    case pointerScroll(x: Double, y: Double, deltaY: Double)
    /// A click of the right or middle button at a viewport point in CSS pixels.
    case pointerButtonClick(x: Double, y: Double, button: ABCore.MouseButton)
    /// The left button pressed at one viewport point and released at another.
    case pointerDrag(from: ViewportPoint, to: ViewportPoint)
    /// The left button pressed at a viewport point and held: the start of a click or of a drag.
    case pointerDown(x: Double, y: Double)
    /// The pointer moved to a viewport point with the left button held, as the hand moved it.
    case pointerDragMove(x: Double, y: Double)
    /// The left button released at a viewport point. `click` is true when it comes up in the cell where
    /// it went down, which makes the press and the release one click.
    case pointerUp(x: Double, y: Double, click: Bool = false)
    /// Text for whatever has the focus in the page, as an input method sends it. Stays inside `Redacted`.
    case insertText(Redacted<String>)
    /// Draw pixel frames with another image protocol; the stream restarts at a fitting size.
    case setGraphics(TerminalGraphicsProtocol)
    /// Load the pictures of the reader image slots that are still pending. Reads the page and changes
    /// nothing in it.
    case loadReaderImages
    /// Clear the terminal and paint every cell again. Handled by the root view through `redrawTerminal`.
    case redraw
    /// Leave the TUI. Handled by the root view through `exitTerminal`.
    case quit

    /// True for what only the holder of the control lease may do.
    public var needsLease: Bool {
        switch self {
        case .refresh, .takeover, .setMode, .pixelViewport, .setGraphics, .loadReaderImages, .redraw, .quit: false
        case .handback, .click, .fill, .type, .press, .select, .navigate, .back, .forward, .reload, .switchTab,
            .newTab, .closeTab, .pointerClick, .pointerScroll, .pointerButtonClick, .pointerDrag, .insertText,
            .pointerDown, .pointerDragMove, .pointerUp:
            true
        }
    }

    /// True for a move of a drag in the making. A newer one right behind it in the queue replaces it.
    public var isDragMove: Bool {
        if case .pointerDragMove = self { true } else { false }
    }

    /// What the status line says once the daemon has answered this intent with `reply`. The daemon is told
    /// the press and the release apart and cannot know that the two were one click; the TUI can.
    public func status(forReply reply: String) -> String {
        if case .pointerUp(_, _, click: true) = self { return Self.clickStatus }
        return reply
    }

    /// The status line after a click with the left button, as the daemon words a click of its own.
    public static let clickStatus = "human clicked viewport"

    /// True for the press and the moves of a held button: the picture follows them, the page stays the
    /// same document, so only the frame is read again.
    public var isMidPress: Bool {
        switch self {
        case .pointerDown, .pointerDragMove: true
        default: false
        }
    }
}

/// The intents that wait for the daemon, as far as a drag needs to know them. The terminal reports a move
/// for every cell the pointer crosses; when the daemon is slower than the hand, the moves that have a
/// newer move right behind them are left out, as a mouse driver leaves out moves the screen cannot follow.
/// A press, a release and every other intent are always sent, in order.
public struct IntentBacklog: Sendable, Equatable {
    private var dragMoves: [Bool] = []

    public init() {}

    public var count: Int { dragMoves.count }
    public var isEmpty: Bool { dragMoves.isEmpty }

    /// Notes an intent that was put in the queue.
    public mutating func enqueue(_ intent: BrowserTUIIntent) {
        dragMoves.append(intent.isDragMove)
    }

    /// Takes the oldest intent out. True when it is a drag move and the next one is too, so sending it
    /// would only delay the newer position.
    public mutating func dequeueIsSuperseded() -> Bool {
        guard !dragMoves.isEmpty else { return false }
        let isDragMove = dragMoves.removeFirst()
        return isDragMove && dragMoves.first == true
    }
}

/// The side of the TUI that talks to the daemon, as the views see it.
public struct BrowserTUIDriver: Sendable {
    /// Starts an intent. Returns at once; the outcome arrives through the store.
    public var dispatch: @Sendable (BrowserTUIIntent) -> Void
    /// Loads the session and then follows its event stream until the task is cancelled. Run from the
    /// root view's `.task`, so nothing polls while the session is quiet.
    public var watch: @Sendable () async -> Void

    public init(
        dispatch: @escaping @Sendable (BrowserTUIIntent) -> Void, watch: @escaping @Sendable () async -> Void
    ) {
        self.dispatch = dispatch
        self.watch = watch
    }

    /// A driver that does nothing, for previews and tests of the views alone.
    public static let inert = Self(dispatch: { _ in }, watch: {})
}
