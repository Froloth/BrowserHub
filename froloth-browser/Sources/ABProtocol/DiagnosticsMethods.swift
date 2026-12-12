public import ABCore

public struct NetworkHarParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// Absolute output path. Nil writes into the session artifacts directory.
    public var path: String?
    /// Keep credential headers, cookies, and query tokens instead of `[REDACTED]`.
    public var showSensitive: Bool?

    public init(session: SessionID, tab: TabID? = nil, path: String? = nil, showSensitive: Bool? = nil) {
        self.session = session
        self.tab = tab
        self.path = path
        self.showSensitive = showSensitive
    }
}

public struct NetworkHarResult: Sendable, Equatable, Codable {
    public var tab: TabID
    public var path: String
    public var entries: Int
    /// Records the tab's buffer dropped before the export, so the HAR misses them.
    public var dropped: Int
    public var sensitiveShown: Bool

    public init(tab: TabID, path: String, entries: Int, dropped: Int, sensitiveShown: Bool) {
        self.tab = tab
        self.path = path
        self.entries = entries
        self.dropped = dropped
        self.sensitiveShown = sensitiveShown
    }
}

public struct TraceStartParams: Sendable, Equatable, Codable {
    public var session: SessionID
    /// Chromium trace categories. Nil or empty records the default categories.
    public var categories: [String]?

    public init(session: SessionID, categories: [String]? = nil) {
        self.session = session
        self.categories = categories
    }
}

public struct TraceStartResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var categories: [String]

    public init(session: SessionID, categories: [String]) {
        self.session = session
        self.categories = categories
    }
}

public struct TraceStopParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var path: String?

    public init(session: SessionID, path: String? = nil) {
        self.session = session
        self.path = path
    }
}

public struct TraceStopResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var path: String
    /// Trace events written to the file.
    public var events: Int
    public var bytes: Int

    public init(session: SessionID, path: String, events: Int, bytes: Int) {
        self.session = session
        self.path = path
        self.events = events
        self.bytes = bytes
    }
}

public struct RecordStartResult: Sendable, Equatable, Codable {
    public var session: SessionID
    /// False when a recording was already running; it keeps its steps.
    public var started: Bool

    public init(session: SessionID, started: Bool) {
        self.session = session
        self.started = started
    }
}

public struct RecordStopParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var path: String?

    public init(session: SessionID, path: String? = nil) {
        self.session = session
        self.path = path
    }
}

public struct RecordStopResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var path: String
    public var steps: Int
    /// Steps whose typed value was withheld from the file.
    public var redactedSteps: Int

    public init(session: SessionID, path: String, steps: Int, redactedSteps: Int) {
        self.session = session
        self.path = path
        self.steps = steps
        self.redactedSteps = redactedSteps
    }
}

public struct RecordStatusResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var recording: Bool
    public var steps: Int

    public init(session: SessionID, recording: Bool, steps: Int) {
        self.session = session
        self.recording = recording
        self.steps = steps
    }
}

/// One replayable command of a recording. Only the fields of its method are set.
///
/// A step never carries a secret: `value` and `text` are absent whenever `redacted` is true. A step with
/// `secretEnv` names the environment variable `replay` reads the value from.
public struct RecordedStep: Sendable, Equatable, Codable {
    /// The method name, such as `page.click`.
    public var method: String
    public var tab: TabID?
    public var url: PageURL?
    public var target: ActionTarget?
    public var value: String?
    public var text: String?
    public var key: String?
    public var button: MouseButton?
    public var doubleClick: Bool?
    public var secretEnv: String?
    public var redacted: Bool?
    /// Selectors read from the element before the action ran, for a target that is an `@eN` ref. A ref
    /// names a position in one snapshot; `replay` tries these first, so a page that numbers its
    /// elements differently still replays.
    public var fallbackTargets: [ActionTarget]?
    /// Where `page.drag` ends.
    public var destination: ActionTarget?
    public var destinationFallbacks: [ActionTarget]?
    /// The options of `page.select`.
    public var values: [String]?
    /// The viewport point of `page.scroll`.
    public var x: Double?
    public var y: Double?
    public var deltaX: Double?
    public var deltaY: Double?

    public init(method: RPCMethod, tab: TabID? = nil) {
        self.method = method.rawValue
        self.tab = tab
    }

    /// True when the typed value was withheld and only an environment variable can supply it.
    public var isRedacted: Bool { redacted == true }
}

/// The file `record stop` writes and `replay` reads.
public struct ActionRecording: Sendable, Equatable, Codable {
    public static let currentVersion = 1

    public var version: Int
    public var steps: [RecordedStep]

    public init(steps: [RecordedStep]) {
        self.version = Self.currentVersion
        self.steps = steps
    }

    /// Decodes a recording and rejects other versions.
    public static func decode(_ bytes: [UInt8]) throws(ABError) -> Self {
        let recording: Self
        do {
            recording = try JSONCoding.decode(Self.self, from: bytes)
        } catch {
            throw ABError(.invalidArguments, "the recording is not a valid action recording")
        }
        guard recording.version == currentVersion else {
            throw ABError(
                .invalidArguments, "unsupported recording version \(recording.version)",
                hint: "this build replays version \(currentVersion)")
        }
        return recording
    }
}

/// Builds HAR 1.2 documents from the network records of a tab. Pure: no clock, no I/O.
public enum HARBuilder {
    /// Query parameter names whose values carry credentials. Compared without case.
    public static let sensitiveQueryNames: Set<String> = [
        "access_token", "api_key", "apikey", "auth", "client_secret", "code", "id_token", "key", "password",
        "refresh_token", "secret", "session", "sessionid", "sig", "signature", "token"
    ]

    public static func document(_ records: [NetworkRecord], showSensitive: Bool, creatorVersion: String) -> JSONValue {
        [
            "log": [
                "version": "1.2",
                "creator": ["name": "froloth-browser", "version": .string(creatorVersion)],
                "pages": [],
                "entries": .array(records.map { entry($0, showSensitive: showSensitive) })
            ]
        ]
    }

    static func entry(_ record: NetworkRecord, showSensitive: Bool) -> JSONValue {
        let url = showSensitive ? record.url : redactQuery(in: record.url)
        let requestHeaders = headers(record.requestHeaders, showSensitive: showSensitive)
        let responseHeaders = headers(record.responseHeaders, showSensitive: showSensitive)
        let size = record.encodedDataLength ?? -1
        var response: [String: JSONValue] = [
            "status": .number(Double(record.status ?? 0)),
            "statusText": "",
            "httpVersion": "HTTP/1.1",
            "cookies": .array(cookies(record.responseHeaders, named: "set-cookie", showSensitive: showSensitive)),
            "headers": .array(requestOrResponse(responseHeaders)),
            "content": ["size": .number(Double(max(size, 0))), "mimeType": .string(record.mimeType ?? "")],
            "redirectURL": .string(headerValue("location", in: record.responseHeaders) ?? ""),
            "headersSize": -1,
            "bodySize": .number(Double(size))
        ]
        if let errorText = record.errorText {
            response["_error"] = .string(errorText)
        }
        var entry: [String: JSONValue] = [
            "startedDateTime": .string(iso8601(milliseconds: record.timestampMs)),
            "time": 0,
            "request": [
                "method": .string(record.method),
                "url": .string(url),
                "httpVersion": "HTTP/1.1",
                "cookies": .array(cookies(record.requestHeaders, named: "cookie", showSensitive: showSensitive)),
                "headers": .array(requestOrResponse(requestHeaders)),
                "queryString": .array(queryString(of: url)),
                "headersSize": -1,
                "bodySize": -1
            ],
            "response": .object(response),
            "cache": [:],
            "timings": ["send": 0, "wait": 0, "receive": 0]
        ]
        if let resourceType = record.resourceType {
            entry["_resourceType"] = .string(resourceType)
        }
        return .object(entry)
    }

    private static func headers(_ headers: [HTTPHeader], showSensitive: Bool) -> [HTTPHeader] {
        showSensitive ? headers : NetworkRecord.maskedHeaders(headers)
    }

    private static func requestOrResponse(_ headers: [HTTPHeader]) -> [JSONValue] {
        headers.map { ["name": .string($0.name), "value": .string($0.value)] }
    }

    private static func headerValue(_ name: String, in headers: [HTTPHeader]) -> String? {
        headers.first { $0.name.lowercased() == name }?.value
    }

    /// Cookie names from `Cookie` (`a=1; b=2`) or every `Set-Cookie` line; values masked unless shown.
    static func cookies(_ headers: [HTTPHeader], named name: String, showSensitive: Bool) -> [JSONValue] {
        let lines = headers.filter { $0.name.lowercased() == name }.flatMap { header in
            header.value.split(separator: "\n").map(String.init)
        }
        let pairs: [Substring] = name == "cookie"
            ? lines.flatMap { $0.split(separator: ";") }
            : lines.compactMap { $0.split(separator: ";").first }
        return pairs.compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let cookieName = String(parts[0]).trimmingSpacesForHAR()
            guard !cookieName.isEmpty else { return nil }
            let value = parts.count > 1 ? String(parts[1]) : ""
            return ["name": .string(cookieName), "value": .string(showSensitive ? value : Redacted<String>.placeholder)]
        }
    }

    /// Replaces the value of every credential-like query parameter with `[REDACTED]`.
    public static func redactQuery(in url: String) -> String {
        guard let question = url.firstIndex(of: "?") else { return url }
        let fragmentStart = url[question...].firstIndex(of: "#") ?? url.endIndex
        let query = url[url.index(after: question)..<fragmentStart]
        let rewritten = query.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, sensitiveQueryNames.contains(parts[0].lowercased()) else { return String(pair) }
            return String(parts[0]) + "=" + Redacted<String>.placeholder
        }
        return String(url[..<question]) + "?" + rewritten.joined(separator: "&") + String(url[fragmentStart...])
    }

    static func queryString(of url: String) -> [JSONValue] {
        guard let question = url.firstIndex(of: "?") else { return [] }
        let fragmentStart = url[question...].firstIndex(of: "#") ?? url.endIndex
        return url[url.index(after: question)..<fragmentStart].split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return ["name": .string(String(parts[0])), "value": .string(parts.count > 1 ? String(parts[1]) : "")]
        }
    }

    /// `2026-12-07T09:30:00.123Z` for milliseconds since 1970, in UTC.
    public static func iso8601(milliseconds: Int64) -> String {
        let millis = Int(((milliseconds % 1000) + 1000) % 1000)
        let seconds = (milliseconds - Int64(millis)) / 1000
        let days = Int((seconds - ((seconds % 86_400) + 86_400) % 86_400) / 86_400)
        let secondOfDay = Int(((seconds % 86_400) + 86_400) % 86_400)
        let date = civilDate(daysSinceEpoch: days)
        let time = [secondOfDay / 3600, secondOfDay % 3600 / 60, secondOfDay % 60]
        return pad(date.year, 4) + "-" + pad(date.month, 2) + "-" + pad(date.day, 2) + "T"
            + time.map { pad($0, 2) }.joined(separator: ":") + "." + pad(millis, 3) + "Z"
    }

    /// Howard Hinnant's `civil_from_days`, for the proleptic Gregorian calendar.
    private static func civilDate(daysSinceEpoch: Int) -> CivilDate {
        let shifted = daysSinceEpoch + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthPrime = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthPrime + 2) / 5 + 1
        let month = monthPrime < 10 ? monthPrime + 3 : monthPrime - 9
        return CivilDate(year: yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month: month, day: day)
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

private struct CivilDate {
    var year: Int
    var month: Int
    var day: Int
}

extension NetworkRecord {
    /// Headers with every sensitive value replaced by `[REDACTED]`, as `masked()` does for a record.
    static func maskedHeaders(_ headers: [HTTPHeader]) -> [HTTPHeader] {
        headers.map { header in
            header.isSensitive ? HTTPHeader(name: header.name, value: Redacted<String>.placeholder) : header
        }
    }
}

extension String {
    func trimmingSpacesForHAR() -> String {
        String(drop { $0 == " " || $0 == "\t" }.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
    }
}
