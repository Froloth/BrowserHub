internal import Foundation

/// A validated page navigation URL (`http://`, `https://`, or `about:blank`).
public struct PageURL: Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(parsing text: String) throws(ABError) {
        guard !text.isEmpty,
            !text.unicodeScalars.contains(where: { scalar in
                scalar.properties.generalCategory == .control || scalar.properties.isWhitespace
            })
        else {
            throw Self.invalid(text)
        }
        if text == "about:blank" {
            self.rawValue = text
            return
        }
        guard let url = URL(string: text),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host, !host.isEmpty
        else {
            throw Self.invalid(text)
        }
        self.rawValue = text
    }

    public var description: String { rawValue }

    public init(from decoder: any Decoder) throws {
        try self.init(parsing: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    private static func invalid(_ text: String) -> ABError {
        ABError(
            .invalidArguments,
            "invalid url",
            hint: "give an http:// or https:// URL, or about:blank",
            details: ["url": .string(String(text.prefix(128)))]
        )
    }
}
