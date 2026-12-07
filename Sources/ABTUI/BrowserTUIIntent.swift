public import ABCore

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
    case navigate(PageURL)
    case back
    case forward
    case reload
    case switchTab(TabID)
    case setMode(BrowserTUIMode)
    /// The cells the pixel pane has for the picture, so frames are asked for at a fitting size.
    case pixelViewport(cols: Int, rows: Int)
    /// A left click at a viewport point in CSS pixels.
    case pointerClick(x: Double, y: Double)
    /// A wheel turn at a viewport point in CSS pixels.
    case pointerScroll(x: Double, y: Double, deltaY: Double)
    /// Leave the TUI. Handled by the root view through `exitTerminal`.
    case quit

    /// True for what only the holder of the control lease may do.
    public var needsLease: Bool {
        switch self {
        case .refresh, .takeover, .setMode, .pixelViewport, .quit: false
        case .handback, .click, .fill, .type, .press, .navigate, .back, .forward, .reload, .switchTab,
            .pointerClick, .pointerScroll:
            true
        }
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
