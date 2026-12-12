public import ABCore

public struct NetworkListParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// Keep only records with this HTTP status.
    public var status: Int?
    /// Keep only records whose URL contains this text.
    public var url: String?
    /// Keep only the newest records, from 1 to 500.
    public var limit: Int?
    /// Show credential headers instead of `[REDACTED]`.
    public var showSensitive: Bool?

    public init(session: SessionID, tab: TabID? = nil, filter: NetworkFilter = NetworkFilter()) {
        self.session = session
        self.tab = tab
        self.status = filter.status
        self.url = filter.urlContains
        self.limit = filter.limit
    }

    public var filter: NetworkFilter { NetworkFilter(status: status, urlContains: url, limit: limit) }
}

public struct NetworkListResult: Sendable, Equatable, Codable {
    public var tab: TabID
    public var records: [NetworkRecord]
    /// Records the tab's buffer dropped because it was full.
    public var dropped: Int
    /// False when every credential header value was replaced by `[REDACTED]`.
    public var sensitiveShown: Bool

    public init(tab: TabID, records: [NetworkRecord], dropped: Int, sensitiveShown: Bool) {
        self.tab = tab
        self.records = records
        self.dropped = dropped
        self.sensitiveShown = sensitiveShown
    }
}

public struct ConsoleListParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var level: ConsoleLevel?
    public var limit: Int?

    public init(session: SessionID, tab: TabID? = nil, level: ConsoleLevel? = nil, limit: Int? = nil) {
        self.session = session
        self.tab = tab
        self.level = level
        self.limit = limit
    }
}

public struct ConsoleListResult: Sendable, Equatable, Codable {
    public var tab: TabID
    public var entries: [ConsoleEntry]
    public var dropped: Int
    /// Whether page console messages and exceptions are being recorded (`console.capture`). When false,
    /// `entries` holds browser log entries only.
    public var capturing: Bool?

    public init(tab: TabID, entries: [ConsoleEntry], dropped: Int, capturing: Bool? = nil) {
        self.tab = tab
        self.entries = entries
        self.dropped = dropped
        self.capturing = capturing
    }
}

public struct ConsoleCaptureParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var enabled: Bool

    public init(session: SessionID, tab: TabID? = nil, enabled: Bool) {
        self.session = session
        self.tab = tab
        self.enabled = enabled
    }
}

/// The result of `console.capture`.
public struct ConsoleCaptureResult: Sendable, Equatable, Codable {
    public var tab: TabID
    public var capturing: Bool
    /// False when capture was already in the requested state.
    public var changed: Bool
    /// What a page can notice while capture is on.
    public var detectable: [String]

    public init(tab: TabID, capturing: Bool, changed: Bool, detectable: [String]) {
        self.tab = tab
        self.capturing = capturing
        self.changed = changed
        self.detectable = detectable
    }
}

/// The result of `network.clear`, `console.clear`, `route.clear`, and `emulate.reset`.
public struct TelemetryClearResult: Sendable, Equatable, Codable {
    public var tab: TabID
    /// How many records, entries, or routes were removed.
    public var cleared: Int

    public init(tab: TabID, cleared: Int) {
        self.tab = tab
        self.cleared = cleared
    }
}

public struct RouteAddParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var pattern: RoutePattern
    /// `block`, `mock`, or `continue`.
    public var action: String
    public var status: Int?
    public var body: String?
    public var contentType: String?
    /// Extra mock response headers as `Name:Value`.
    public var headers: [String]?

    public init(session: SessionID, tab: TabID? = nil, pattern: RoutePattern, action: RouteAction) {
        self.session = session
        self.tab = tab
        self.pattern = pattern
        self.action = action.name
        if case .mock(let response) = action {
            status = response.status
            body = response.body
            contentType = response.contentType
            headers = response.headers.isEmpty ? nil : response.headers.map { $0.name + ":" + $0.value }
        }
    }

    /// The validated action these params describe.
    public func routeAction() throws(ABError) -> RouteAction {
        let mockOptions = status != nil || body != nil || contentType != nil || headers != nil
        switch action {
        case "block", "continue":
            guard !mockOptions else {
                throw ABError(.invalidArguments, "status, body, content type, and headers need --action mock")
            }
            return action == "block" ? .block : .continue
        case "mock":
            var parsed: [HTTPHeader] = []
            for text in headers ?? [] {
                parsed.append(try HTTPHeader(parsing: text))
            }
            let defaults = MockResponse()
            return .mock(
                try MockResponse(
                    status: status ?? defaults.status, body: body ?? defaults.body,
                    contentType: contentType ?? defaults.contentType, headers: parsed
                ).validated())
        default:
            throw ABError(
                .invalidArguments, "invalid route action \(String(action.prefix(32)))",
                hint: "use block, mock, or continue")
        }
    }
}

public struct RouteRemoveParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// The rule id, such as `r1`.
    public var id: String

    public init(session: SessionID, tab: TabID? = nil, id: String) {
        self.session = session
        self.tab = tab
        self.id = id
    }
}

/// The result of `route.add`, `route.list`, and `route.remove`.
public struct RouteListResult: Sendable, Equatable, Codable {
    public var tab: TabID
    /// Every rule of the tab after the command.
    public var routes: [RouteRule]
    /// The rule the command added or removed.
    public var changed: RouteRule?

    public init(tab: TabID, routes: [RouteRule], changed: RouteRule? = nil) {
        self.tab = tab
        self.routes = routes
        self.changed = changed
    }
}

public struct EmulateViewportParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var width: Int
    public var height: Int
    public var scale: Double?
    public var mobile: Bool?

    public init(session: SessionID, tab: TabID? = nil, viewport: ViewportOverride) {
        self.session = session
        self.tab = tab
        self.width = viewport.width
        self.height = viewport.height
        self.scale = viewport.deviceScaleFactor == 1 ? nil : viewport.deviceScaleFactor
        self.mobile = viewport.mobile ? true : nil
    }

    public func viewport() throws(ABError) -> ViewportOverride {
        try ViewportOverride(width: width, height: height, deviceScaleFactor: scale ?? 1, mobile: mobile ?? false)
    }
}

public struct EmulateUserAgentParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var userAgent: String

    public init(session: SessionID, tab: TabID? = nil, userAgent: String) {
        self.session = session
        self.tab = tab
        self.userAgent = userAgent
    }
}

public struct EmulationResult: Sendable, Equatable, Codable {
    public var tab: TabID
    public var emulation: EmulationState

    public init(tab: TabID, emulation: EmulationState) {
        self.tab = tab
        self.emulation = emulation
    }
}
