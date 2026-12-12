internal import Foundation

/// A URL glob of a route: `*` matches any run of characters (also none), every other character matches
/// itself. The pattern covers the whole URL, so `*/api/*` matches `http://host/api/x` but `/api/` does not.
public struct RoutePattern: Sendable, Hashable, Codable, CustomStringConvertible {
    public static let maxLength = 2048

    public let rawValue: String

    public init(parsing text: String) throws(ABError) {
        guard !text.isEmpty, text.utf8.count <= Self.maxLength, !text.contains(where: \.isNewline) else {
            throw ABError(
                .invalidArguments, "invalid route pattern",
                hint: "give a URL glob such as *://example.test/api/* (at most \(Self.maxLength) bytes)")
        }
        self.rawValue = text
    }

    public init(from decoder: any Decoder) throws {
        try self.init(parsing: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    /// True when the whole of `url` matches. Linear in the URL length times the number of `*`.
    public func matches(_ url: String) -> Bool {
        let parts = rawValue.split(separator: "*", omittingEmptySubsequences: false).map(Substring.init)
        var rest = Substring(url)
        guard let first = parts.first, rest.hasPrefix(first) else { return false }
        rest = rest.dropFirst(first.count)
        guard parts.count > 1 else { return rest.isEmpty }
        for middle in parts.dropFirst().dropLast() where !middle.isEmpty {
            guard let found = rest.range(of: middle) else { return false }
            rest = rest[found.upperBound...]
        }
        let last = parts[parts.count - 1]
        return rest.count >= last.count && rest.hasSuffix(last)
    }
}

/// The response a `mock` route answers with.
public struct MockResponse: Sendable, Equatable, Codable {
    public var status: Int
    public var body: String
    public var contentType: String
    public var headers: [HTTPHeader]

    public init(
        status: Int = 200,
        body: String = "",
        contentType: String = "text/plain; charset=utf-8",
        headers: [HTTPHeader] = []
    ) {
        self.status = status
        self.body = body
        self.contentType = contentType
        self.headers = headers
    }

    public func validated() throws(ABError) -> Self {
        guard (100...599).contains(status) else {
            throw ABError(.invalidArguments, "a mock status must be between 100 and 599")
        }
        guard !contentType.isEmpty, !contentType.contains(where: \.isNewline) else {
            throw ABError(.invalidArguments, "invalid mock content type")
        }
        return self
    }
}

/// What a route does with a request that matches it.
public enum RouteAction: Sendable, Equatable, Codable {
    /// Fails the request as blocked by the client.
    case block
    /// Answers without contacting the server.
    case mock(MockResponse)
    /// Lets the request go to the server unchanged.
    case `continue`

    public var name: String {
        switch self {
        case .block: "block"
        case .mock: "mock"
        case .continue: "continue"
        }
    }

    private struct Wire: Codable {
        var kind: String
        var mock: MockResponse?
    }

    public init(from decoder: any Decoder) throws {
        let wire = try Wire(from: decoder)
        switch (wire.kind, wire.mock) {
        case ("block", _): self = .block
        case ("continue", _): self = .continue
        case ("mock", let mock?): self = .mock(mock)
        default:
            throw ABError(.invalidArguments, "invalid route action")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        if case .mock(let response) = self {
            try Wire(kind: name, mock: response).encode(to: encoder)
        } else {
            try Wire(kind: name, mock: nil).encode(to: encoder)
        }
    }
}

/// One interception rule of a tab.
public struct RouteRule: Sendable, Equatable, Codable {
    /// `r1`, `r2`, ... in the order the rules were added to the tab.
    public var id: String
    public var pattern: RoutePattern
    public var action: RouteAction
    /// Requests this rule decided.
    public var hits: Int

    public init(id: String, pattern: RoutePattern, action: RouteAction, hits: Int = 0) {
        self.id = id
        self.pattern = pattern
        self.action = action
        self.hits = hits
    }
}

/// The interception rules of a tab. The first rule, in the order added, whose pattern matches decides.
public struct RouteTable: Sendable, Equatable {
    public static let maxRules = 100

    public private(set) var rules: [RouteRule] = []
    private var nextNumber = 1

    public init() {}

    public var isEmpty: Bool { rules.isEmpty }

    public mutating func add(_ pattern: RoutePattern, action: RouteAction) throws(ABError) -> RouteRule {
        guard rules.count < Self.maxRules else {
            throw ABError(.invalidArguments, "a tab holds at most \(Self.maxRules) routes", hint: "run `route clear`")
        }
        let rule = RouteRule(id: "r\(nextNumber)", pattern: pattern, action: action)
        nextNumber += 1
        rules.append(rule)
        return rule
    }

    public mutating func remove(id: String) throws(ABError) -> RouteRule {
        guard let index = rules.firstIndex(where: { $0.id == id }) else {
            throw ABError(
                .targetNotFound, "no route \(String(id.prefix(32)))", hint: "run `froloth-browser route list`",
                details: ["route": .string(String(id.prefix(32)))])
        }
        return rules.remove(at: index)
    }

    /// Removes every rule. Returns how many there were. Rule ids keep counting up.
    public mutating func removeAll() -> Int {
        let count = rules.count
        rules.removeAll()
        return count
    }

    /// The rule that decides `url`, counting the hit; nil when no rule matches.
    public mutating func decide(_ url: String) -> RouteRule? {
        guard let index = rules.firstIndex(where: { $0.pattern.matches(url) }) else { return nil }
        rules[index].hits += 1
        return rules[index]
    }
}

/// A device metrics override (`emulate viewport`).
public struct ViewportOverride: Sendable, Equatable, Codable {
    public var width: Int
    public var height: Int
    public var deviceScaleFactor: Double
    public var mobile: Bool

    public init(width: Int, height: Int, deviceScaleFactor: Double = 1, mobile: Bool = false) throws(ABError) {
        guard (1...10_000).contains(width), (1...10_000).contains(height) else {
            throw ABError(.invalidArguments, "viewport width and height must be between 1 and 10000")
        }
        guard deviceScaleFactor > 0, deviceScaleFactor <= 10 else {
            throw ABError(.invalidArguments, "the scale must be greater than 0 and at most 10")
        }
        self.width = width
        self.height = height
        self.deviceScaleFactor = deviceScaleFactor
        self.mobile = mobile
    }
}

/// The emulation overrides active in a tab.
public struct EmulationState: Sendable, Equatable, Codable {
    public var viewport: ViewportOverride?
    public var userAgent: String?

    public init(viewport: ViewportOverride? = nil, userAgent: String? = nil) {
        self.viewport = viewport
        self.userAgent = userAgent
    }

    /// Rejects an empty user agent or one with line breaks.
    public static func validateUserAgent(_ text: String) throws(ABError) {
        guard !text.isEmpty, text.utf8.count <= 1024, !text.contains(where: \.isNewline) else {
            throw ABError(.invalidArguments, "a user agent must be 1 to 1024 bytes on one line")
        }
    }
}
