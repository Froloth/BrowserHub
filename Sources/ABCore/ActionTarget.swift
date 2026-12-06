/// An element target passed to an action or query (`@eN` or `css=<selector>`).
public enum ActionTarget: Sendable, Hashable, Codable, CustomStringConvertible {
    case elementRef(Int)
    case css(String)

    public init(parsing text: String) throws(ABError) {
        if text.hasPrefix("@") {
            let ref = try Ref(parsing: text)
            switch ref {
            case .element(let number):
                self = .elementRef(number)
            case .frame:
                throw ABError(
                    .invalidArguments,
                    "\(text) names a frame, not an element",
                    hint: "use an @eN element ref from `snapshot`",
                    details: ["ref": .string(text)]
                )
            }
            return
        }
        if text.hasPrefix("css=") {
            let selector = String(text.dropFirst(4))
            guard !selector.allSatisfy(\.isWhitespace) else {
                throw ABError(
                    .invalidArguments,
                    "css selector must not be empty",
                    hint: "pass css=<selector>, for example css=button[type=submit]",
                    details: ["target": .string(text)]
                )
            }
            self = .css(selector)
            return
        }
        throw ABError(
            .invalidArguments,
            "invalid target",
            hint: "use an @eN ref from `snapshot` or css=<selector>",
            details: ["target": .string(String(text.prefix(64)))]
        )
    }

    public var description: String {
        switch self {
        case .elementRef(let number): "@e\(number)"
        case .css(let selector): "css=\(selector)"
        }
    }

    public init(from decoder: any Decoder) throws {
        try self.init(parsing: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public enum MouseButton: String, Sendable, Codable, CaseIterable {
    case left
    case middle
    case right
}
