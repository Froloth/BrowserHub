/// A validated handle for one browser tab in a session: `t1`, `t2`, ...
public struct TabID: Sendable, Hashable, Codable, CustomStringConvertible, Comparable {
    public static let first = TabID(unchecked: 1)
    static let maxDigits = 9

    public let number: Int

    public var rawValue: String { "t\(number)" }
    public var description: String { rawValue }

    public init(number: Int) throws(ABError) {
        guard (1...999_999_999).contains(number) else {
            throw Self.invalid(String(number))
        }
        self.number = number
    }

    /// Parses the text form: `t` followed by a positive integer without a leading zero.
    public init(parsing text: String) throws(ABError) {
        let bytes = Array(text.utf8)
        guard bytes.count >= 2,
            bytes.count <= 1 + Self.maxDigits,
            bytes[0] == UInt8(ascii: "t"),
            bytes[1] != UInt8(ascii: "0"),
            bytes[1...].allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
            let parsed = Int(String(decoding: bytes[1...], as: UTF8.self))
        else {
            throw Self.invalid(text)
        }
        self.number = parsed
    }

    package init(unchecked number: Int) {
        self.number = number
    }

    public init(from decoder: any Decoder) throws {
        try self.init(parsing: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func < (lhs: TabID, rhs: TabID) -> Bool {
        lhs.number < rhs.number
    }

    private static func invalid(_ text: String) -> ABError {
        ABError(
            .invalidArguments,
            "invalid tab id",
            hint: "a tab id looks like t1 or t2; run `agent-browser tab list`",
            details: ["tab": .string(String(text.prefix(32)))]
        )
    }
}

/// Snapshot metadata for one open tab in a session.
public struct TabInfo: Sendable, Equatable, Codable {
    public var id: TabID
    public var url: String
    public var title: String
    public var active: Bool
    public var opener: TabID?

    public init(id: TabID, url: String, title: String, active: Bool, opener: TabID? = nil) {
        self.id = id
        self.url = url
        self.title = title
        self.active = active
        self.opener = opener
    }
}
