public import ABCore

public struct NavigationOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var title: String
    public var generation: Int
    public var navigated: Bool
}

public struct ActionOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var navigated: Bool
    public var domChanged: Bool
    public var snapshot: Snapshot?
    public var openedTab: TabID?
}

public struct WaitOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var matched: Bool
}

public struct EvalOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var value: JSONValue
}

public struct ScreenshotOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var path: String?
    public var bytes: Int
    public var base64: String?
}

public struct PropertyOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var property: PageProperty
    public var value: JSONValue
}

/// The unnormalized accessibility trees of a tab together with the page location they were read from.
public struct CollectedRawSnapshot: Sendable, Equatable {
    public var raw: RawSnapshot
    public var url: String
    public var title: String
}

/// The location and title of the main frame at the time they were read.
struct PageSummary: Sendable, Equatable {
    var url: String
    var title: String
}
