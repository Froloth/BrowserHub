/// A handle that a snapshot gives the caller: `@e12` names a page element, `@f2` names a frame.
public enum Ref: Sendable, Hashable, CustomStringConvertible {
    case element(Int)
    case frame(Int)

    static let maxDigits = 9

    /// Parses the text form: `@e` or `@f`, then a number from 1 with no leading zero.
    public init(parsing text: String) throws(ABError) {
        let bytes = Array(text.utf8)
        guard bytes.count >= 3, bytes.count <= 2 + Self.maxDigits, bytes[0] == UInt8(ascii: "@"),
            bytes[2] != UInt8(ascii: "0"),
            bytes[2...].allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
            let number = Int(String(decoding: bytes[2...], as: UTF8.self))
        else {
            throw Self.invalid(text)
        }
        switch bytes[1] {
        case UInt8(ascii: "e"): self = .element(number)
        case UInt8(ascii: "f"): self = .frame(number)
        default: throw Self.invalid(text)
        }
    }

    public var description: String {
        switch self {
        case .element(let number): "@e\(number)"
        case .frame(let number): "@f\(number)"
        }
    }

    private static func invalid(_ text: String) -> ABError {
        ABError(
            .invalidArguments, "invalid ref",
            hint: "a ref looks like @e12 or @f2 and comes from the output of `snapshot`",
            details: ["ref": .string(String(text.prefix(32)))])
    }
}
