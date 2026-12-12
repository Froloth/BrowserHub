/// A first-in, first-out buffer that keeps the newest `capacity` elements and counts what it dropped.
public struct TelemetryRing<Element: Sendable>: Sendable {
    public let capacity: Int
    public private(set) var elements: [Element] = []
    /// Elements pushed out because the buffer was full, since the last `removeAll`.
    public private(set) var droppedCount = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    public mutating func append(_ element: Element) {
        if elements.count == capacity {
            elements.removeFirst()
            droppedCount += 1
        }
        elements.append(element)
    }

    /// Changes the newest element that matches `predicate`. Returns the changed element, or nil.
    @discardableResult
    public mutating func updateLast(
        where predicate: (Element) -> Bool,
        change: (inout Element) -> Void
    ) -> Element? {
        guard let index = elements.lastIndex(where: predicate) else { return nil }
        change(&elements[index])
        return elements[index]
    }

    /// Empties the buffer and resets the drop counter. Returns how many elements it held.
    @discardableResult
    public mutating func removeAll() -> Int {
        let count = elements.count
        elements.removeAll()
        droppedCount = 0
        return count
    }
}

/// One HTTP header of a request or response.
public struct HTTPHeader: Sendable, Equatable, Codable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    /// Header names whose values carry credentials. They are shown as `[REDACTED]` by default.
    public static let sensitiveNames: Set<String> = [
        "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key"
    ]

    public var isSensitive: Bool { Self.sensitiveNames.contains(name.lowercased()) }

    /// Parses `Name:Value` (the value may contain further colons; surrounding spaces are trimmed).
    public init(parsing text: String) throws(ABError) {
        guard let colon = text.firstIndex(of: ":") else {
            throw ABError(.invalidArguments, "a header must look like Name:Value", hint: "for example X-Test:1")
        }
        let headerName = String(text[..<colon]).trimmingSpaces()
        let headerValue = String(text[text.index(after: colon)...]).trimmingSpaces()
        let separators = "()<>@,;:\\\"/[]?={} \t"
        guard !headerName.isEmpty, !headerName.contains(where: { separators.contains($0) || $0.isNewline }),
            !headerValue.contains(where: \.isNewline)
        else {
            throw ABError(.invalidArguments, "invalid header \(String(text.prefix(64)))")
        }
        self.init(name: headerName, value: headerValue)
    }

    /// Sorted by name so output is stable whatever order the browser reported.
    public static func sortedByName(_ headers: [String: String]) -> [Self] {
        headers.map { Self(name: $0.key, value: $0.value) }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
}

extension String {
    func trimmingSpaces() -> String {
        String(drop { $0 == " " || $0 == "\t" }.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
    }
}

/// One network request of a tab and, once known, its response.
public struct NetworkRecord: Sendable, Equatable, Codable {
    public var requestId: String
    public var url: String
    public var method: String
    /// The HTTP status; nil until the response arrives or when the request failed.
    public var status: Int?
    public var mimeType: String?
    /// The CDP resource type, such as `Document`, `Fetch`, or `Script`.
    public var resourceType: String?
    public var requestHeaders: [HTTPHeader]
    public var responseHeaders: [HTTPHeader]
    /// Bytes received over the wire, once loading finished.
    public var encodedDataLength: Int?
    /// Why the request failed, such as `net::ERR_BLOCKED_BY_CLIENT`.
    public var errorText: String?
    /// True once the request finished or failed.
    public var finished: Bool
    /// When the request was sent, in milliseconds since 1970.
    public var timestampMs: Int64
    public var tab: TabID?

    public init(requestId: String, url: String, method: String, timestampMs: Int64, tab: TabID? = nil) {
        self.requestId = requestId
        self.url = url
        self.method = method
        self.requestHeaders = []
        self.responseHeaders = []
        self.finished = false
        self.timestampMs = timestampMs
        self.tab = tab
    }

    /// The same record with every sensitive header value replaced by `[REDACTED]`.
    public func masked() -> Self {
        var copy = self
        copy.requestHeaders = Self.mask(requestHeaders)
        copy.responseHeaders = Self.mask(responseHeaders)
        return copy
    }

    private static func mask(_ headers: [HTTPHeader]) -> [HTTPHeader] {
        headers.map { header in
            header.isSensitive ? HTTPHeader(name: header.name, value: Redacted<String>.placeholder) : header
        }
    }
}

/// What `network list` keeps.
public struct NetworkFilter: Sendable, Equatable {
    public var status: Int?
    public var urlContains: String?
    /// The newest `limit` records; nil keeps every record.
    public var limit: Int?

    public init(status: Int? = nil, urlContains: String? = nil, limit: Int? = nil) {
        self.status = status
        self.urlContains = urlContains
        self.limit = limit
    }

    public func apply(_ records: [NetworkRecord]) -> [NetworkRecord] {
        let kept = records.filter { record in
            (status.map { record.status == $0 } ?? true)
                && (urlContains.map { record.url.contains($0) } ?? true)
        }
        guard let limit else { return kept }
        return Array(kept.suffix(max(0, limit)))
    }
}

/// The severity of a console entry.
public enum ConsoleLevel: String, Sendable, Codable, CaseIterable {
    case debug
    case log
    case info
    case warning
    case error

    /// Maps the level names of `Runtime.consoleAPICalled` and `Log.entryAdded`.
    public init(cdpName: String) {
        switch cdpName {
        case "debug", "verbose", "trace": self = .debug
        case "info": self = .info
        case "warning", "warn": self = .warning
        case "error", "assert": self = .error
        default: self = .log
        }
    }

    public init(parsing text: String) throws(ABError) {
        guard let level = Self(rawValue: text.lowercased()) else {
            throw ABError(
                .invalidArguments, "invalid console level \(String(text.prefix(32)))",
                hint: "use debug, log, info, warning, or error")
        }
        self = level
    }
}

/// Where a console entry came from.
public enum ConsoleSource: String, Sendable, Codable {
    /// `console.*` calls of the page.
    case console
    /// An uncaught exception.
    case exception
    /// A browser log entry (`Log.entryAdded`), such as a failed resource load.
    case browser
}

/// One console message, uncaught exception, or browser log entry of a tab.
public struct ConsoleEntry: Sendable, Equatable, Codable {
    public var level: ConsoleLevel
    public var source: ConsoleSource
    public var text: String
    public var url: String?
    public var lineNumber: Int?
    /// Milliseconds since 1970.
    public var timestampMs: Int64
    public var tab: TabID?

    /// Text longer than this is cut, so one noisy page cannot fill the daemon's memory.
    public static let maxTextLength = 4096

    public init(level: ConsoleLevel, source: ConsoleSource, text: String, timestampMs: Int64, tab: TabID? = nil) {
        self.level = level
        self.source = source
        self.text = String(text.prefix(Self.maxTextLength))
        self.timestampMs = timestampMs
        self.tab = tab
    }
}

/// Capacities of the per-tab telemetry buffers.
public enum TelemetryLimits {
    public static let networkRecords = 500
    public static let consoleEntries = 500
}
