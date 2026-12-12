public import ABCore

/// Method names of the client/daemon protocol.
public enum RPCMethod: String, Sendable, CaseIterable {
    case hello = "hello"
    case daemonStatus = "daemon.status"
    case daemonStop = "daemon.stop"
    case sessionOpen = "session.open"
    case sessionList = "session.list"
    case sessionClose = "session.close"
    case sessionResume = "session.resume"
    case sessionRelaunch = "session.relaunch"
    case sessionConnect = "session.connect"
    case pageOpen = "page.open"
    case pageSnapshot = "page.snapshot"
    case pageClick = "page.click"
    case pageFill = "page.fill"
    case pageType = "page.type"
    case pagePress = "page.press"
    case pageWait = "page.wait"
    case pageEval = "page.eval"
    case pageScreenshot = "page.screenshot"
    case pageGet = "page.get"
    case pageBack = "page.back"
    case pageForward = "page.forward"
    case pageReload = "page.reload"
    case tabList = "tab.list"
    case tabNew = "tab.new"
    case tabSwitch = "tab.switch"
    case tabClose = "tab.close"
    case dialogStatus = "dialog.status"
    case dialogAccept = "dialog.accept"
    case dialogDismiss = "dialog.dismiss"
    case cookieList = "cookie.list"
    case cookieSet = "cookie.set"
    case cookieDelete = "cookie.delete"
    case cookieClear = "cookie.clear"
    case storageList = "storage.list"
    case storageGet = "storage.get"
    case storageSet = "storage.set"
    case storageDelete = "storage.delete"
    case storageClear = "storage.clear"
    case downloadList = "download.list"
    case downloadWait = "download.wait"
    case pageUpload = "page.upload"
    case pagePDF = "page.pdf"
    case networkList = "network.list"
    case networkClear = "network.clear"
    case consoleList = "console.list"
    case consoleClear = "console.clear"
    case routeAdd = "route.add"
    case routeList = "route.list"
    case routeRemove = "route.remove"
    case routeClear = "route.clear"
    case emulateViewport = "emulate.viewport"
    case emulateUserAgent = "emulate.ua"
    case emulateReset = "emulate.reset"
    case eventsList = "events.list"
    case eventsSubscribe = "events.subscribe"
    case controlStatus = "control.status"
    case controlRequestHuman = "control.requestHuman"
    case controlTakeover = "control.takeover"
    case controlHandback = "control.handback"
    case controlWaitHumanDone = "control.waitHumanDone"
    case controlHumanInput = "control.humanInput"
    case pageScreencast = "page.screencast"
    case networkHar = "network.har"
    case traceStart = "trace.start"
    case traceStop = "trace.stop"
    case recordStart = "record.start"
    case recordStop = "record.stop"
    case recordStatus = "record.status"
    case pageHover = "page.hover"
    case pageSelect = "page.select"
    case pageDrag = "page.drag"
    case pageScroll = "page.scroll"
    case consoleCapture = "console.capture"
}

public struct HelloParams: Sendable, Equatable, Codable {
    public var protocolVersion: Int
    public var clientBuild: String
    /// Who sent the connection, for the write queue the daemon keeps between agent sessions. The daemon
    /// reads the process ID from the socket itself.
    public var agent: String?
    public var agentSession: String?
    public var project: String?

    public init(
        protocolVersion: Int, clientBuild: String, agent: String? = nil, agentSession: String? = nil,
        project: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.clientBuild = clientBuild
        self.agent = agent
        self.agentSession = agentSession
        self.project = project
    }
}

public struct HelloResult: Sendable, Equatable, Codable {
    public var protocolVersion: Int
    public var daemonBuild: String
    public var pid: Int32
    public var sessionCount: Int

    public init(protocolVersion: Int, daemonBuild: String, pid: Int32, sessionCount: Int) {
        self.protocolVersion = protocolVersion
        self.daemonBuild = daemonBuild
        self.pid = pid
        self.sessionCount = sessionCount
    }
}

public struct BrowserInfo: Sendable, Equatable, Codable {
    /// For example `Chrome/159.0.8154.58`.
    public var product: String
    /// CDP protocol version reported by the browser.
    public var protocolVersion: String
    public var pid: Int32
    public var headless: Bool
    /// What lets a site recognize this browser as automated. A browser driven over a debugging connection
    /// always reports `navigator.webdriver`; a headless one also names `HeadlessChrome` in its user agent.
    /// froloth-browser does not hide these signals; work that must not look automated belongs in the user's
    /// own browser.
    public var detectable: [String]?

    public init(product: String, protocolVersion: String, pid: Int32, headless: Bool, detectable: [String]? = nil) {
        self.product = product
        self.protocolVersion = protocolVersion
        self.pid = pid
        self.headless = headless
        self.detectable = detectable
    }

    /// The signals a page can read from a browser in this mode.
    public static func automationSignals(headless: Bool) -> [String] {
        headless ? ["navigator.webdriver", "HeadlessChrome user agent"] : ["navigator.webdriver"]
    }
}

public enum SessionState: String, Sendable, Codable {
    case running
    case crashed
}

public struct SessionInfo: Sendable, Equatable, Codable {
    public var id: SessionID
    public var state: SessionState
    /// The named profile the session uses. Nil for a session whose profile is deleted when it closes.
    public var profile: ProfileName?
    public var browser: BrowserInfo
    /// The session's policy. Nil when the session allows everything.
    public var policy: PolicyConfig?

    public init(
        id: SessionID,
        state: SessionState,
        profile: ProfileName? = nil,
        browser: BrowserInfo,
        policy: PolicyConfig? = nil
    ) {
        self.id = id
        self.state = state
        self.profile = profile
        self.browser = browser
        self.policy = policy
    }
}

public struct SessionOpenParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var profile: ProfileName?
    /// Hosts the session may open (`example.com` or `*.example.com`). Empty or nil allows every host.
    public var allowDomains: [String]?
    /// Hosts the session may never open. A deny rule wins over an allow rule.
    public var denyDomains: [String]?
    /// False blocks `eval` and `wait --fn`. Nil allows them.
    public var allowEval: Bool?
    /// False shows a browser window. Nil keeps the mode of a running session; a new session runs headless.
    public var headless: Bool?

    public init(
        session: SessionID,
        profile: ProfileName? = nil,
        policy: PolicyConfig = .permissive,
        headless: Bool? = nil
    ) {
        self.session = session
        self.profile = profile
        self.headless = headless
        self.allowDomains = policy.allowDomains.isEmpty ? nil : policy.allowDomains
        self.denyDomains = policy.denyDomains.isEmpty ? nil : policy.denyDomains
        self.allowEval = policy.allowEval ? nil : false
    }

    /// The policy these params ask for.
    public var policy: PolicyConfig {
        PolicyConfig(allowDomains: allowDomains ?? [], denyDomains: denyDomains ?? [], allowEval: allowEval ?? true)
    }
}

public struct SessionParams: Sendable, Equatable, Codable {
    public var session: SessionID

    public init(session: SessionID) {
        self.session = session
    }
}

public struct SessionOpenResult: Sendable, Equatable, Codable {
    public var session: SessionInfo
    /// False when the session already existed and was reused.
    public var created: Bool

    public init(session: SessionInfo, created: Bool) {
        self.session = session
        self.created = created
    }
}

public struct SessionListResult: Sendable, Equatable, Codable {
    public var sessions: [SessionInfo]

    public init(sessions: [SessionInfo]) {
        self.sessions = sessions
    }
}

public struct DaemonStatusResult: Sendable, Equatable, Codable {
    public var pid: Int32
    public var daemonBuild: String
    public var protocolVersion: Int
    public var sessions: [SessionInfo]

    public init(pid: Int32, daemonBuild: String, protocolVersion: Int, sessions: [SessionInfo]) {
        self.pid = pid
        self.daemonBuild = daemonBuild
        self.protocolVersion = protocolVersion
        self.sessions = sessions
    }
}

public struct Acknowledgement: Sendable, Equatable, Codable {
    public var ok: Bool

    public init() {
        self.ok = true
    }
}
