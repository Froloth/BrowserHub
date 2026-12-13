public import ABCore

/// A key as macOS sends it: virtual key code, characters and modifier bits. Built from the `Input.dispatchKeyEvent`
/// parameters that BrowserKit's `CDPEngine` sends, so the WebKit backend presses keys the same way.
public struct MacKey: Sendable, Equatable {
    public let keyCode: UInt16
    public let characters: String
    public let charactersIgnoringModifiers: String
    /// CDP modifier bits: 1 alt, 2 ctrl, 4 cmd, 8 shift.
    public let modifiers: Int

    private static let named: [String: (UInt16, String)] = [
        "Enter": (36, "\r"), "Tab": (48, "\t"), "Escape": (53, "\u{1b}"), "Backspace": (51, "\u{7f}"),
        "Delete": (117, "\u{F728}"), "Space": (49, " "), "ArrowUp": (126, "\u{F700}"), "ArrowDown": (125, "\u{F701}"),
        "ArrowLeft": (123, "\u{F702}"), "ArrowRight": (124, "\u{F703}"), "PageUp": (116, "\u{F72C}"),
        "PageDown": (121, "\u{F72D}"), "Home": (115, "\u{F729}"), "End": (119, "\u{F72B}")
    ]
    private static let letters: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45,
        "m": 46
    ]
    private static let digits: [Character: UInt16] = [
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29
    ]
    private static let punctuation: [Character: UInt16] = [
        "=": 24, "-": 27, "]": 30, "[": 33, "'": 39, ";": 41, "\\": 42, ",": 43, "/": 44, ".": 47, "`": 50
    ]

    /// The key of `code` (for example "Enter", "KeyA", "Digit1") or, without one, of the one character `key`.
    public init(code: String?, key: String, text: String?, modifiers: Int) throws(ABError) {
        self.modifiers = modifiers
        if let code, let (keyCode, characters) = Self.named[code] {
            (self.keyCode, self.characters, charactersIgnoringModifiers) = (keyCode, characters, characters)
            return
        }
        guard key.count == 1, let character = key.lowercased().first else {
            throw ABError(.invalidArguments, "the WebKit backend cannot press \"\(key)\"")
        }
        keyCode = Self.letters[character] ?? Self.digits[character] ?? Self.punctuation[character] ?? 0
        characters = text ?? key
        charactersIgnoringModifiers = key.lowercased()
    }
}
