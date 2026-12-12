public import ABCore

/// Params of `session.resume` and `session.relaunch`.
public struct SessionModeParams: Sendable, Equatable, Codable {
    public var session: SessionID
    /// The browser mode to end in; nil keeps the recorded or current mode.
    public var headless: Bool?

    public init(session: SessionID, headless: Bool? = nil) {
        self.session = session
        self.headless = headless
    }
}

/// The result of `session.resume` and `session.relaunch`.
public struct SessionRestoreResult: Sendable, Equatable, Codable {
    public var session: SessionInfo
    /// False when `session.resume` found the session already running and left it as it was.
    public var restored: Bool
    /// The open tabs after the command, in tab order.
    public var tabs: [TabInfo]
    /// Cookies carried over to the new browser (`session.relaunch` only).
    public var cookies: Int?
    /// Recorded URLs that were not reopened: blocked by the policy, not openable, or failed to load.
    public var skipped: [String]

    public init(session: SessionInfo, restored: Bool, tabs: [TabInfo], cookies: Int? = nil, skipped: [String] = []) {
        self.session = session
        self.restored = restored
        self.tabs = tabs
        self.cookies = cookies
        self.skipped = skipped
    }
}
