/// Finds elements by their visible text: `text=Sign in` (substring, any case) or `text="Sign in"` (exact).
public struct TextSelector: Sendable, Hashable, Codable {
    /// Whitespace is already normalized.
    public var query: String
    /// True when the whole name must equal `query`; false for a case-insensitive substring match.
    public var exact: Bool

    public init(query: String, exact: Bool) {
        self.query = query
        self.exact = exact
    }
}

/// Finds elements by accessibility role: `role=button[name="Continue"]` or `role=heading[level=1]`.
public struct RoleSelector: Sendable, Hashable, Codable {
    /// Lower-case role name as the snapshot prints it, such as `button` or `textbox`.
    public var role: String
    /// Whitespace is already normalized.
    public var name: String?
    /// Applies to `name`: true when the whole name must equal it, false for a case-insensitive substring.
    public var exact: Bool
    public var level: Int?

    public init(role: String, name: String? = nil, exact: Bool = false, level: Int? = nil) {
        self.role = role
        self.name = name
        self.exact = exact
        self.level = level
    }
}

/// An element target passed to an action or query: `@eN`, `css=<selector>`, `text=<text>` or `role=<role>`.
public enum ActionTarget: Sendable, Hashable, Codable, CustomStringConvertible {
    case elementRef(Int)
    case css(String)
    case text(TextSelector)
    case role(RoleSelector)

    public init(parsing text: String) throws(ABError) {
        if text.hasPrefix("@") {
            self = try Self.elementRef(parsing: text)
        } else if text.hasPrefix("css=") {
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
        } else if text.hasPrefix("text=") {
            self = .text(try SelectorGrammar.textSelector(String(text.dropFirst(5)), target: text))
        } else if text.hasPrefix("role=") {
            self = .role(try SelectorGrammar.roleSelector(String(text.dropFirst(5)), target: text))
        } else {
            throw ABError(
                .invalidArguments,
                "invalid target",
                hint: "use an @eN ref from `snapshot`, css=<selector>, text=<text>, or role=<role>[name=\"…\"]",
                details: ["target": .string(String(text.prefix(64)))]
            )
        }
    }

    private static func elementRef(parsing text: String) throws(ABError) -> Self {
        switch try Ref(parsing: text) {
        case .element(let number):
            return .elementRef(number)
        case .frame:
            throw ABError(
                .invalidArguments,
                "\(text) names a frame, not an element",
                hint: "use an @eN element ref from `snapshot`",
                details: ["ref": .string(text)]
            )
        }
    }

    /// The canonical text form. Parsing it gives back an equal target.
    public var description: String {
        switch self {
        case .elementRef(let number):
            return "@e\(number)"
        case .css(let selector):
            return "css=\(selector)"
        case .text(let selector):
            return selector.exact ? "text=\"\(SelectorGrammar.escaped(selector.query))\"" : "text=\(selector.query)"
        case .role(let selector):
            var result = "role=\(selector.role)"
            if let name = selector.name {
                result += "[name=\"\(SelectorGrammar.escaped(name))\"]" + (selector.exact ? "" : "[exact=false]")
            }
            if let level = selector.level {
                result += "[level=\(level)]"
            }
            return result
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

/// The payload grammar of `text=` and `role=` targets.
enum SelectorGrammar {
    private static let maxLevelDigits = 4

    static func textSelector(_ payload: String, target: String) throws(ABError) -> TextSelector {
        let trimmed = String(payload.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed())
        if let first = trimmed.first, first == "\"" || first == "'" {
            var cursor = SelectorCursor(trimmed, target: target)
            let query = try nonEmpty(try cursor.quoted(), target: target)
            guard cursor.isAtEnd else {
                throw invalid("unexpected text after the closing quote", target: target)
            }
            return TextSelector(query: query, exact: true)
        }
        let query = try nonEmpty(trimmed, target: target)
        if let first = query.first, first == "\"" || first == "'" {
            throw invalid("quote a query that starts with \(first)", target: target)
        }
        return TextSelector(query: query, exact: false)
    }

    static func roleSelector(_ payload: String, target: String) throws(ABError) -> RoleSelector {
        var cursor = SelectorCursor(payload, target: target)
        let role = cursor.take { $0 != "[" }
        guard !role.isEmpty, role.allSatisfy(isRoleCharacter) else {
            throw invalid("a role is lower-case letters and digits, such as button or heading", target: target)
        }
        var selector = RoleSelector(role: role)
        var seenKeys: Set<String> = []
        var explicitExact: Bool?
        while !cursor.isAtEnd {
            let key = try clauseKey(&cursor, seenKeys: &seenKeys, target: target)
            switch key {
            case "name":
                (selector.name, selector.exact) = try nameValue(&cursor, target: target)
            case "exact":
                explicitExact = try exactValue(cursor.take { $0 != "]" }, target: target)
            case "level":
                selector.level = try levelValue(cursor.take { $0 != "]" }, target: target)
            default:
                throw invalid("unknown key \(key.prefix(16)); use name, exact, or level", target: target)
            }
            try closeClause(&cursor, key: key, target: target)
        }
        if let explicitExact {
            guard selector.name != nil else { throw invalid("exact needs a name", target: target) }
            selector.exact = explicitExact
        }
        return selector
    }

    /// Reads `[key=` and returns the key. A key may appear once.
    private static func clauseKey(
        _ cursor: inout SelectorCursor,
        seenKeys: inout Set<String>,
        target: String
    ) throws(ABError) -> String {
        cursor.advance()
        let key = cursor.take { $0 != "=" && $0 != "]" }
        guard cursor.current == "=" else { throw invalid("expected [key=value]", target: target) }
        cursor.advance()
        guard seenKeys.insert(key).inserted else { throw invalid("duplicate key \(key)", target: target) }
        return key
    }

    /// Reads the `]` that ends a clause and checks that only another clause may follow.
    private static func closeClause(_ cursor: inout SelectorCursor, key: String, target: String) throws(ABError) {
        guard cursor.current == "]" else { throw invalid("missing ] after \(key)", target: target) }
        cursor.advance()
        guard cursor.isAtEnd || cursor.current == "[" else {
            throw invalid("unexpected text after ]", target: target)
        }
    }

    /// Escapes `\` and `"` so the text can sit between double quotes.
    static func escaped(_ text: String) -> String {
        var result = ""
        for character in text {
            if character == "\"" || character == "\\" {
                result.append("\\")
            }
            result.append(character)
        }
        return result
    }

    private static func nameValue(_ cursor: inout SelectorCursor, target: String) throws(ABError) -> (String, Bool) {
        if cursor.current == "\"" || cursor.current == "'" {
            return (try nonEmpty(try cursor.quoted(), target: target), true)
        }
        return (try nonEmpty(cursor.take { $0 != "]" }, target: target), false)
    }

    private static func exactValue(_ text: String, target: String) throws(ABError) -> Bool {
        switch text {
        case "true": return true
        case "false": return false
        default: throw invalid("exact must be true or false", target: target)
        }
    }

    private static func levelValue(_ text: String, target: String) throws(ABError) -> Int {
        guard !text.isEmpty, text.count <= maxLevelDigits, text.allSatisfy(\.isASCII),
            text.allSatisfy(\.isNumber), let level = Int(text), level >= 1
        else {
            throw invalid("level must be a whole number from 1", target: target)
        }
        return level
    }

    private static func nonEmpty(_ text: String, target: String) throws(ABError) -> String {
        let normalized = SnapshotText.normalized(text)
        guard !normalized.isEmpty else {
            throw invalid("the text to match must not be empty", target: target)
        }
        return normalized
    }

    private static func isRoleCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLowercase || character.isNumber)
    }

    static func invalid(_ reason: String, target: String) -> ABError {
        ABError(
            .invalidArguments,
            "invalid selector: \(reason)",
            hint: #"examples: text=Sign in, text="Sign in", role=button[name="Continue"], role=heading[level=1]"#,
            details: ["target": .string(String(target.prefix(64)))]
        )
    }
}

/// Reads a selector payload one character at a time.
private struct SelectorCursor {
    private let characters: [Character]
    private let target: String
    private var index = 0

    init(_ text: String, target: String) {
        self.characters = Array(text)
        self.target = target
    }

    var isAtEnd: Bool { index >= characters.count }
    var current: Character? { isAtEnd ? nil : characters[index] }

    mutating func advance() {
        index += 1
    }

    mutating func take(while predicate: (Character) -> Bool) -> String {
        let start = index
        while index < characters.count, predicate(characters[index]) {
            index += 1
        }
        return String(characters[start..<index])
    }

    /// Reads a string in `"` or `'` quotes. Inside, `\"`, `\'` and `\\` stand for the character after the slash.
    mutating func quoted() throws(ABError) -> String {
        let quote = characters[index]
        index += 1
        var result = ""
        while index < characters.count {
            let character = characters[index]
            index += 1
            if character == quote {
                return result
            }
            if character == "\\" {
                guard index < characters.count, ["\"", "'", "\\"].contains(characters[index]) else {
                    throw SelectorGrammar.invalid(#"only \", \' and \\ escapes are allowed"#, target: target)
                }
                result.append(characters[index])
                index += 1
            } else {
                result.append(character)
            }
        }
        throw SelectorGrammar.invalid("unclosed quote", target: target)
    }
}

public enum MouseButton: String, Sendable, Codable, CaseIterable {
    case left
    case middle
    case right
}
