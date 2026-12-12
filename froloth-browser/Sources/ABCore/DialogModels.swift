/// The kind of a JavaScript dialog (`alert()`, `confirm()`, `prompt()`, or a `beforeunload` prompt).
public enum DialogKind: String, Sendable, Codable, CaseIterable {
    case alert
    case confirm
    case prompt
    case beforeunload
}

/// A JavaScript dialog that is open in a tab and blocks the page until it is accepted or dismissed.
public struct PendingDialog: Sendable, Equatable, Codable {
    /// Longest message kept, in characters.
    public static let maxMessageLength = 2048

    public var kind: DialogKind
    /// The dialog text. Page text is untrusted: control characters are replaced and it is cut to
    /// `maxMessageLength` characters.
    public var message: String
    /// The prefilled answer of a `prompt()`.
    public var defaultPrompt: String?
    /// The URL of the frame that opened the dialog.
    public var url: String

    public init(kind: DialogKind, message: String, defaultPrompt: String? = nil, url: String) {
        self.kind = kind
        self.message = Self.clean(message)
        self.defaultPrompt = defaultPrompt.map(Self.clean)
        self.url = url
    }

    /// Replaces control characters with spaces and cuts the text, so page text cannot steer a terminal.
    static func clean(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            scalars.append(scalar.properties.generalCategory == .control ? " " : scalar)
        }
        let cleaned = String(scalars)
        guard cleaned.count > maxMessageLength else { return cleaned }
        return String(cleaned.prefix(maxMessageLength)) + "…"
    }
}

/// How a pending dialog is answered.
public enum DialogResponse: Sendable, Equatable {
    /// Accept the dialog; `promptText` answers a `prompt()`.
    case accept(promptText: String?)
    case dismiss

    public var accepts: Bool {
        if case .accept = self { return true }
        return false
    }

    /// Rejects prompt text on anything but an accepted `prompt()`.
    public func validate(for dialog: PendingDialog) throws(ABError) {
        guard case .accept(let promptText) = self, promptText != nil, dialog.kind != .prompt else { return }
        throw ABError(
            .invalidArguments, "--text answers only a prompt dialog; the open dialog is \(dialog.kind.rawValue)",
            hint: "run `froloth-browser dialog accept` without --text")
    }
}
