/// A validated session name. It is used as a directory name, so the allowed
/// alphabet is deliberately small.
public struct SessionID: Sendable, Hashable, Codable, CustomStringConvertible {
    public static let `default` = SessionID(unchecked: "default")
    public static let maxLength = 64

    public let rawValue: String

    public init(_ rawValue: String) throws(ABError) {
        guard Self.isValid(rawValue) else {
            throw ABError(
                .invalidArguments,
                "invalid session id",
                hint: "use 1-\(Self.maxLength) characters from A-Z a-z 0-9 . _ - and do not start with a dot",
                details: ["session": .string(String(rawValue.prefix(Self.maxLength)))]
            )
        }
        self.rawValue = rawValue
    }

    private init(unchecked rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    public static func isValid(_ candidate: String) -> Bool {
        let bytes = candidate.utf8
        guard (1...maxLength).contains(bytes.count), bytes.first != UInt8(ascii: ".") else { return false }
        return bytes.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
                true
            default:
                false
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        try self.init(try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
