/// Parsed key specification for `press` (`Enter`, `Control+a`, `Shift+Tab`, etc.).
public struct KeyPress: Sendable, Equatable {
    public static let altModifier = 1
    public static let controlModifier = 2
    public static let metaModifier = 4
    public static let shiftModifier = 8

    public var key: String
    public var code: String
    public var windowsVirtualKeyCode: Int
    public var text: String?
    public var modifiers: Int

    public init(key: String, code: String, windowsVirtualKeyCode: Int, text: String?, modifiers: Int) {
        self.key = key
        self.code = code
        self.windowsVirtualKeyCode = windowsVirtualKeyCode
        self.text = text
        self.modifiers = modifiers
    }

    public init(parsing spec: String) throws(ABError) {
        guard !spec.isEmpty else {
            throw Self.invalid(spec, message: "key must not be empty")
        }

        let (modifierTokens, keyToken) = try Self.splitSpec(spec)
        var modifiers = 0
        for token in modifierTokens {
            let bit = try Self.modifierBit(for: token, spec: spec)
            guard (modifiers & bit) == 0 else {
                throw Self.invalid(spec, message: "duplicate modifier \(token)")
            }
            modifiers |= bit
        }

        let suppressesText = (modifiers & (Self.controlModifier | Self.metaModifier)) != 0
        if let named = Self.namedKey(keyToken, suppressesText: suppressesText) {
            self.init(
                key: named.key, code: named.code, windowsVirtualKeyCode: named.vk,
                text: named.text, modifiers: modifiers)
            return
        }

        guard keyToken.count == 1, let character = keyToken.first,
            let scalar = character.unicodeScalars.first, keyToken.unicodeScalars.count == 1,
            scalar.properties.generalCategory != .control,
            character == " " || !character.isWhitespace
        else {
            throw Self.invalid(spec, message: "unknown key \(keyToken)")
        }

        if character == " " {
            self.init(
                key: " ", code: "Space", windowsVirtualKeyCode: 32,
                text: suppressesText ? nil : " ", modifiers: modifiers)
            return
        }

        if let ascii = scalar.value <= 127 ? Int(scalar.value) : nil {
            if (65...90).contains(ascii) || (97...122).contains(ascii) {
                let upperScalar = ascii >= 97 ? ascii - 32 : ascii
                let upperChar = Character(UnicodeScalar(upperScalar)!)
                let lowerChar = Character(UnicodeScalar(upperScalar + 32)!)
                let shifted = (modifiers & Self.shiftModifier) != 0 || (65...90).contains(ascii)
                let output = String(shifted ? upperChar : lowerChar)
                self.init(
                    key: output, code: "Key\(upperChar)", windowsVirtualKeyCode: upperScalar,
                    text: suppressesText ? nil : output, modifiers: modifiers)
                return
            }
            if (48...57).contains(ascii) {
                let text = String(character)
                self.init(
                    key: text, code: "Digit\(character)", windowsVirtualKeyCode: ascii,
                    text: suppressesText ? nil : text, modifiers: modifiers)
                return
            }
            let mapped = Self.punctuationMap[character]
            let key = String(character)
            self.init(
                key: key, code: mapped?.code ?? "", windowsVirtualKeyCode: mapped?.vk ?? 0,
                text: suppressesText ? nil : key, modifiers: modifiers)
            return
        }

        let key = String(character)
        self.init(
            key: key, code: "", windowsVirtualKeyCode: 0,
            text: suppressesText ? nil : key, modifiers: modifiers)
    }

    private static func splitSpec(_ spec: String) throws(ABError) -> ([String], String) {
        if spec == "+" {
            return ([], "+")
        }
        if spec.hasSuffix("++") {
            let prefix = String(spec.dropLast(2))
            let parts = prefix.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            if parts.contains(where: \.isEmpty) {
                throw invalid(spec, message: "invalid key combination")
            }
            return (parts, "+")
        }
        if spec.hasSuffix("+") {
            throw invalid(spec, message: "missing key after '+'")
        }
        let parts = spec.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if parts.contains(where: \.isEmpty) {
            throw invalid(spec, message: "invalid key combination")
        }
        return (Array(parts.dropLast()), parts[parts.index(before: parts.endIndex)])
    }

    private static func modifierBit(for token: String, spec: String) throws(ABError) -> Int {
        switch token.lowercased() {
        case "alt", "option": altModifier
        case "control", "ctrl": controlModifier
        case "meta", "command", "cmd": metaModifier
        case "shift": shiftModifier
        default: throw invalid(spec, message: "unknown modifier \(token)")
        }
    }

    private static func namedKey(_ token: String, suppressesText: Bool) -> (key: String, code: String, vk: Int, text: String?)? {
        switch token.lowercased() {
        case "enter": ("Enter", "Enter", 13, suppressesText ? nil : "\r")
        case "tab": ("Tab", "Tab", 9, nil)
        case "escape", "esc": ("Escape", "Escape", 27, nil)
        case "backspace": ("Backspace", "Backspace", 8, nil)
        case "delete": ("Delete", "Delete", 46, nil)
        case "space": (" ", "Space", 32, suppressesText ? nil : " ")
        case "arrowup": ("ArrowUp", "ArrowUp", 38, nil)
        case "arrowdown": ("ArrowDown", "ArrowDown", 40, nil)
        case "arrowleft": ("ArrowLeft", "ArrowLeft", 37, nil)
        case "arrowright": ("ArrowRight", "ArrowRight", 39, nil)
        case "home": ("Home", "Home", 36, nil)
        case "end": ("End", "End", 35, nil)
        case "pageup": ("PageUp", "PageUp", 33, nil)
        case "pagedown": ("PageDown", "PageDown", 34, nil)
        default: nil
        }
    }

    private static let punctuationMap: [Character: (code: String, vk: Int)] = [
        "`": ("Backquote", 192), "~": ("Backquote", 192),
        "!": ("Digit1", 49), "@": ("Digit2", 50), "#": ("Digit3", 51), "$": ("Digit4", 52),
        "%": ("Digit5", 53), "^": ("Digit6", 54), "&": ("Digit7", 55), "*": ("Digit8", 56),
        "(": ("Digit9", 57), ")": ("Digit0", 48),
        "-": ("Minus", 189), "_": ("Minus", 189),
        "=": ("Equal", 187), "+": ("Equal", 187),
        "[": ("BracketLeft", 219), "{": ("BracketLeft", 219),
        "]": ("BracketRight", 221), "}": ("BracketRight", 221),
        "\\": ("Backslash", 220), "|": ("Backslash", 220),
        ";": ("Semicolon", 186), ":": ("Semicolon", 186),
        "'": ("Quote", 222), "\"": ("Quote", 222),
        ",": ("Comma", 188), "<": ("Comma", 188),
        ".": ("Period", 190), ">": ("Period", 190),
        "/": ("Slash", 191), "?": ("Slash", 191),
    ]

    private static func invalid(_ spec: String, message: String) -> ABError {
        ABError(
            .invalidArguments,
            message,
            hint: "pass a key like Enter, Tab, Escape, a, or Shift+Tab",
            details: ["key": .string(String(spec.prefix(64)))]
        )
    }
}
