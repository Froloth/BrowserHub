/// A terminal color.
public enum TUIColor: Sendable, Hashable {
    /// One of the 16 named colors: 0–7 normal, 8–15 bright.
    case ansi(UInt8)
    /// An entry of the 256-color palette.
    case indexed(UInt8)
    case rgb(red: UInt8, green: UInt8, blue: UInt8)

    public static let black = Self.ansi(0)
    public static let red = Self.ansi(1)
    public static let green = Self.ansi(2)
    public static let yellow = Self.ansi(3)
    public static let blue = Self.ansi(4)
    public static let magenta = Self.ansi(5)
    public static let cyan = Self.ansi(6)
    public static let white = Self.ansi(7)
    public static let brightBlack = Self.ansi(8)
    public static let brightWhite = Self.ansi(15)

    /// SGR parameters that select this color as foreground or background.
    func sgrParameters(background: Bool) -> [Int] {
        switch self {
        case .ansi(let index):
            let code = Int(index & 0x0F)
            let base = code < 8 ? 30 : 82
            return [base + code + (background ? 10 : 0)]
        case .indexed(let index):
            return [background ? 48 : 38, 5, Int(index)]
        case let .rgb(red, green, blue):
            return [background ? 48 : 38, 2, Int(red), Int(green), Int(blue)]
        }
    }

    var dumpName: String {
        switch self {
        case .ansi(let index): return "ansi\(index)"
        case .indexed(let index): return "idx\(index)"
        case let .rgb(red, green, blue): return "rgb(\(red),\(green),\(blue))"
        }
    }
}

public struct TextAttributes: OptionSet, Sendable, Hashable {
    public static let bold = Self(rawValue: 1 << 0)
    public static let dim = Self(rawValue: 1 << 1)
    public static let underline = Self(rawValue: 1 << 2)
    public static let inverse = Self(rawValue: 1 << 3)

    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// Attribute and SGR parameter pairs in the order the encoder emits them.
    static let sgrTable: [(attribute: Self, parameter: Int)] = [
        (.bold, 1), (.dim, 2), (.underline, 4), (.inverse, 7)
    ]

    static let dumpNames: [(attribute: Self, name: String)] = [
        (.bold, "bold"), (.dim, "dim"), (.underline, "underline"), (.inverse, "inverse")
    ]
}

/// Colors and text attributes.
///
/// The same type serves as a resolved cell style and as a patch. Consecutive style modifiers on a view
/// merge into one `TUIStyle` when the view is built, so a row that repeats many times carries one shared
/// value instead of a chain of wrappers.
public struct TUIStyle: Sendable, Hashable {
    public static let plain = Self()

    /// `nil` keeps the inherited color, or the terminal default at the root.
    public var foreground: TUIColor?
    public var background: TUIColor?
    public var enabled: TextAttributes = []
    /// Attributes a patch switches off. Always empty in a resolved style.
    public var disabled: TextAttributes = []

    public init(foreground: TUIColor? = nil, background: TUIColor? = nil, attributes: TextAttributes = []) {
        self.foreground = foreground
        self.background = background
        self.enabled = attributes
    }

    public var isPlain: Bool { self == .plain }

    /// This style with `patch` applied on top. The result is still a patch.
    public func merging(_ patch: Self) -> Self {
        var result = self
        result.foreground = patch.foreground ?? foreground
        result.background = patch.background ?? background
        result.enabled = enabled.subtracting(patch.disabled).union(patch.enabled)
        result.disabled = disabled.subtracting(patch.enabled).union(patch.disabled)
        return result
    }

    /// The style a cell gets when `patch` is applied to this inherited style.
    func resolving(_ patch: Self) -> Self {
        var result = merging(patch)
        result.disabled = []
        return result
    }

    func setting(_ attribute: TextAttributes, _ isOn: Bool) -> Self {
        var patch = Self()
        if isOn {
            patch.enabled = attribute
        } else {
            patch.disabled = attribute
        }
        return merging(patch)
    }

    func adding(_ attributes: TextAttributes) -> Self {
        var result = self
        result.enabled.formUnion(attributes)
        return result
    }

    var dumpDescription: String {
        var parts: [String] = []
        if let foreground { parts.append("fg=\(foreground.dumpName)") }
        if let background { parts.append("bg=\(background.dumpName)") }
        parts += TextAttributes.dumpNames.filter { enabled.contains($0.attribute) }.map(\.name)
        return parts.joined(separator: " ")
    }
}

public enum BorderStyle: Sendable, Equatable {
    case single
    case rounded
    case double

    /// Glyphs in the order top-left, top-right, bottom-left, bottom-right, horizontal, vertical.
    var glyphs: [Character] {
        switch self {
        case .single: return ["┌", "┐", "└", "┘", "─", "│"]
        case .rounded: return ["╭", "╮", "╰", "╯", "─", "│"]
        case .double: return ["╔", "╗", "╚", "╝", "═", "║"]
        }
    }
}
