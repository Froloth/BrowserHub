public import ABCore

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
