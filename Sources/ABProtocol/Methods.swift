public import ABCore

/// Method names of the client/daemon protocol.
public enum RPCMethod: String, Sendable, CaseIterable {
    case hello = "hello"
    case daemonStatus = "daemon.status"
    case daemonStop = "daemon.stop"
    case sessionOpen = "session.open"
    case sessionList = "session.list"
    case sessionClose = "session.close"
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
}

public struct HelloParams: Sendable, Equatable, Codable {
    public var protocolVersion: Int
    public var clientBuild: String

    public init(protocolVersion: Int, clientBuild: String) {
        self.protocolVersion = protocolVersion
        self.clientBuild = clientBuild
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

    public init(product: String, protocolVersion: String, pid: Int32, headless: Bool) {
        self.product = product
        self.protocolVersion = protocolVersion
        self.pid = pid
        self.headless = headless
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

    public init(id: SessionID, state: SessionState, profile: ProfileName? = nil, browser: BrowserInfo) {
        self.id = id
        self.state = state
        self.profile = profile
        self.browser = browser
    }
}

public struct SessionOpenParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var profile: ProfileName?

    public init(session: SessionID, profile: ProfileName? = nil) {
        self.session = session
        self.profile = profile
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

public struct PageOpenParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var url: PageURL
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, url: PageURL, timeoutMs: Int? = nil) {
        self.session = session
        self.tab = tab
        self.url = url
        self.timeoutMs = timeoutMs
    }
}

public struct PageNavigationResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var title: String
    public var generation: Int
    public var navigated: Bool

    public init(tab: String, url: String, title: String, generation: Int, navigated: Bool) {
        self.tab = tab
        self.url = url
        self.title = title
        self.generation = generation
        self.navigated = navigated
    }
}

public struct PageSnapshotParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var mode: SnapshotMode?

    public init(session: SessionID, tab: TabID? = nil, mode: SnapshotMode? = nil) {
        self.session = session
        self.tab = tab
        self.mode = mode
    }
}

public struct PageClickParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    public var button: MouseButton?
    public var doubleClick: Bool?
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        button: MouseButton? = nil,
        doubleClick: Bool? = nil,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.button = button
        self.doubleClick = doubleClick
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PageFillParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    public var value: String
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        value: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.value = value
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PageTypeParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    public var text: String
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        text: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.text = text
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PagePressParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var key: String
    public var target: ActionTarget?
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        key: String,
        target: ActionTarget? = nil,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.key = key
        self.target = target
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct ActionResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var navigated: Bool
    public var domChanged: Bool
    public var snapshot: Snapshot?
    public var openedTab: TabID?

    public init(
        tab: String,
        url: String,
        generation: Int,
        navigated: Bool,
        domChanged: Bool,
        snapshot: Snapshot? = nil,
        openedTab: TabID? = nil
    ) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.navigated = navigated
        self.domChanged = domChanged
        self.snapshot = snapshot
        self.openedTab = openedTab
    }
}

public struct PageWaitParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget?
    public var state: TargetWaitState?
    public var text: String?
    public var url: String?
    public var load: Bool?
    public var fn: String?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget? = nil,
        state: TargetWaitState? = nil,
        text: String? = nil,
        url: String? = nil,
        load: Bool? = nil,
        fn: String? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.state = state
        self.text = text
        self.url = url
        self.load = load
        self.fn = fn
        self.timeoutMs = timeoutMs
    }

    public func waitSpec() throws(ABError) -> WaitSpec {
        try WaitSpec(
            target: target,
            state: state ?? .visible,
            text: text,
            urlSubstring: url,
            loadComplete: load ?? false,
            predicateJS: fn
        ).validated()
    }
}

public struct PageWaitResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var matched: Bool

    public init(tab: String, url: String, generation: Int, matched: Bool) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.matched = matched
    }
}

public struct PageEvalParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var expression: String
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, expression: String, timeoutMs: Int? = nil) {
        self.session = session
        self.tab = tab
        self.expression = expression
        self.timeoutMs = timeoutMs
    }
}

public struct PageEvalResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var value: JSONValue

    public init(tab: String, url: String, generation: Int, value: JSONValue) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.value = value
    }
}

public struct PageScreenshotParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var outputPath: String?
    public var fullPage: Bool?
    public var inline: Bool?

    public init(session: SessionID, tab: TabID? = nil, outputPath: String? = nil, fullPage: Bool? = nil, inline: Bool? = nil) {
        self.session = session
        self.tab = tab
        self.outputPath = outputPath
        self.fullPage = fullPage
        self.inline = inline
    }
}

public struct PageScreenshotResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var path: String?
    public var bytes: Int
    public var base64: String?

    public init(tab: String, url: String, generation: Int, path: String? = nil, bytes: Int, base64: String? = nil) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.path = path
        self.bytes = bytes
        self.base64 = base64
    }
}

public struct PageGetParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var property: PageProperty
    public var target: ActionTarget?
    public var attribute: String?
    public var expectedGeneration: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        property: PageProperty,
        target: ActionTarget? = nil,
        attribute: String? = nil,
        expectedGeneration: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.property = property
        self.target = target
        self.attribute = attribute
        self.expectedGeneration = expectedGeneration
    }
}

public struct PageGetResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var property: PageProperty
    public var value: JSONValue

    public init(tab: String, url: String, generation: Int, property: PageProperty, value: JSONValue) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.property = property
        self.value = value
    }
}

public struct PageHistoryParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, timeoutMs: Int? = nil) {
        self.session = session
        self.tab = tab
        self.timeoutMs = timeoutMs
    }
}

public struct TabListParams: Sendable, Equatable, Codable {
    public var session: SessionID

    public init(session: SessionID) {
        self.session = session
    }
}

public struct TabListResult: Sendable, Equatable, Codable {
    public var tabs: [TabInfo]

    public init(tabs: [TabInfo]) {
        self.tabs = tabs
    }
}

public struct TabNewParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var url: PageURL?
    public var timeoutMs: Int?

    public init(session: SessionID, url: PageURL? = nil, timeoutMs: Int? = nil) {
        self.session = session
        self.url = url
        self.timeoutMs = timeoutMs
    }
}

public struct TabNewResult: Sendable, Equatable, Codable {
    public var tab: TabInfo
    public var navigated: Bool
    public var generation: Int

    public init(tab: TabInfo, navigated: Bool, generation: Int) {
        self.tab = tab
        self.navigated = navigated
        self.generation = generation
    }
}

public struct TabSwitchParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID

    public init(session: SessionID, tab: TabID) {
        self.session = session
        self.tab = tab
    }
}

public struct TabSwitchResult: Sendable, Equatable, Codable {
    public var tab: TabInfo

    public init(tab: TabInfo) {
        self.tab = tab
    }
}

public struct TabCloseParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?

    public init(session: SessionID, tab: TabID? = nil) {
        self.session = session
        self.tab = tab
    }
}

public struct TabCloseResult: Sendable, Equatable, Codable {
    public var closedTab: TabID
    public var activeTab: TabID

    public init(closedTab: TabID, activeTab: TabID) {
        self.closedTab = closedTab
        self.activeTab = activeTab
    }
}
