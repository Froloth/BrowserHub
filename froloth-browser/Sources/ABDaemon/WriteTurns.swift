public import ABCore

/// The process on the other end of a connection, read from the socket by the daemon, never from what the
/// client says about itself.
public struct PeerProcess: Sendable, Equatable {
    public var pid: Int32
    /// Seconds since 1970 when the process started, so a reused process ID is not taken for it.
    public var startTime: Double?

    public init(pid: Int32, startTime: Double?) {
        self.pid = pid
        self.startTime = startTime
    }
}

/// One agent session as the write queue sees it: what its client said in `hello`, and the process the
/// socket belongs to.
public struct TurnHolder: Sendable, Equatable {
    public var agent: String
    public var session: String
    public var project: String
    public var pid: Int32
    public var processStart: Double?

    public init(agent: String, session: String, project: String, pid: Int32, processStart: Double?) {
        self.agent = agent
        self.session = session
        self.project = project
        self.pid = pid
        self.processStart = processStart
    }
}

/// The queue that lets one agent session at a time run a write command on a browser session. The
/// `browserctl` daemon backs it with BrowserKit's engine queue, so `browserctl status` shows both.
public protocol WriteTurns: Sendable {
    /// Waits in FIFO order up to `seconds` and takes `resource`. Throws `busy` when the time runs out.
    func take(_ resource: String, by holder: TurnHolder, purpose: String, seconds: Double) async throws(ABError)
    func give(_ resource: String, by session: String) async
    /// Gives back everything of a session whose connection closed.
    func giveAll(by session: String) async
}

/// BrowserHub's own Chrome: a separate profile, headless by default, driven over a CDP pipe. Sites can
/// tell it is automated (`navigator.webdriver`, the `HeadlessChrome` user agent), and its name says so.
public enum AutomatedChrome {
    public static let engine = "automated_chrome"

    /// The write-queue resource of one browser session. Sessions have their own Chrome, so they do not
    /// wait for each other.
    public static func resource(session: String) -> String {
        "browser:\(engine)/\(session)"
    }
}
