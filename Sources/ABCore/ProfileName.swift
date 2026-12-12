/// A validated profile name. It is used as a directory name and follows the rules of a session name.
public struct ProfileName: Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) throws(ABError) {
        guard SessionID.isValid(rawValue) else {
            throw ABError(
                .invalidArguments,
                "invalid profile name",
                hint: "use 1-\(SessionID.maxLength) characters from A-Z a-z 0-9 . _ - and do not start with a dot",
                details: ["profile": .string(String(rawValue.prefix(SessionID.maxLength)))]
            )
        }
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        try self.init(try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
