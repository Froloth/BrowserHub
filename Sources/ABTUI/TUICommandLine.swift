public import ABCore
public import TerminalUI

/// What a line typed after `:` asks for.
public enum TUICommandOutcome: Sendable, Equatable {
    case intent(BrowserTUIIntent)
    /// Open the input of an element, so its text is typed there and not on the command line.
    case edit(TUIEditor)
    /// The line cannot run. The text says why.
    case failure(String)
    /// Show or hide the logs beside the page.
    case toggleLogs
    /// Find text in the page, as `/` does.
    case find(String)
    /// Draw the pixel view with another image protocol.
    case graphics(TerminalGraphicsProtocol)
}

/// Parses the `:` command line. Pure: it reads the state and changes nothing.
public enum TUICommandLine {
    public static let help =
        "q · takeover · handback · open <url> · back · forward · reload · click @eN · fill @eN · "
        + "type @eN · press <key> [@eN] · tab tN · semantic · reader · pixel · logs · find <text> · "
        + "graphics kitty|half-block · refresh"

    private static let simple: [String: BrowserTUIIntent] = [
        "q": .quit, "quit": .quit, "exit": .quit,
        "t": .takeover, "takeover": .takeover,
        "h": .handback, "handback": .handback,
        "r": .refresh, "refresh": .refresh, "snapshot": .refresh,
        "back": .back, "forward": .forward, "reload": .reload,
        "pixel": .setMode(.pixel), "semantic": .setMode(.semantic), "reader": .setMode(.reader)
    ]
    private static let graphicsNames: [String: TerminalGraphicsProtocol] = [
        "kitty": .kitty, "half": .halfBlock, "half-block": .halfBlock, "halfblock": .halfBlock
    ]

    public static func parse(_ line: String, rows: [TreeRow]) -> TUICommandOutcome {
        let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let verb = words.first?.lowercased() else { return .failure("type a command: \(help)") }
        let arguments = Array(words.dropFirst())
        if let intent = simple[verb] {
            return arguments.isEmpty ? .intent(intent) : .failure("\(verb) takes no argument")
        }
        switch verb {
        case "open", "goto": return open(arguments)
        case "click": return click(arguments)
        case "fill": return edit(.fill, arguments, rows: rows)
        case "type": return edit(.type, arguments, rows: rows)
        case "press": return press(arguments)
        case "tab": return tab(arguments)
        default: return scene(verb, arguments)
        }
    }

    /// The commands that change only the scene: the logs, find in page, and the image protocol.
    private static func scene(_ verb: String, _ arguments: [String]) -> TUICommandOutcome {
        switch verb {
        case "logs":
            return arguments.isEmpty ? .toggleLogs : .failure("logs takes no argument")
        case "find":
            let query = arguments.joined(separator: " ")
            return query.isEmpty ? .failure("usage: find <text>") : .find(query)
        case "graphics":
            guard arguments.count == 1, let name = graphicsNames[arguments[0].lowercased()] else {
                return .failure("usage: graphics kitty|half-block")
            }
            return .graphics(name)
        default:
            return .failure("unknown command \(TUIText.clipped(verb, to: 24)): \(help)")
        }
    }

    /// A URL typed by a person: `http`, `https` or `about:blank`, and a bare host as `https`.
    public static func pageURL(_ text: String) -> PageURL? {
        let candidates = text.contains("://") || text == "about:blank" ? [text] : [text, "https://" + text]
        return candidates.lazy.compactMap { try? PageURL(parsing: $0) }.first
    }

    private static func open(_ arguments: [String]) -> TUICommandOutcome {
        guard arguments.count == 1, let text = arguments.first else { return .failure("usage: open <url>") }
        guard let url = pageURL(text) else { return .failure("not an http or https URL") }
        return .intent(.navigate(url))
    }

    private static func click(_ arguments: [String]) -> TUICommandOutcome {
        guard arguments.count == 1, let number = elementNumber(arguments.first) else {
            return .failure("usage: click @eN")
        }
        return .intent(.click(ref: number))
    }

    /// `fill @e2` opens the input of the element. `fill @e1 some text` sends the text at once, but
    /// never for a protected element: its text must not be typed where it is echoed.
    private static func edit(_ kind: TUIEditor.Kind, _ arguments: [String], rows: [TreeRow]) -> TUICommandOutcome {
        guard let number = elementNumber(arguments.first) else {
            return .failure("usage: \(kind.rawValue) @eN [text]")
        }
        let row = rows.first { $0.elementNumber == number }
        let isSecure = row?.isProtected ?? false
        let text = arguments.dropFirst().joined(separator: " ")
        if text.isEmpty {
            let label = row.map { "\($0.role) \"\($0.name)\"" } ?? "element"
            return .edit(TUIEditor(ref: number, label: label, kind: kind, isSecure: isSecure))
        }
        guard !isSecure else {
            return .failure("@e\(number) is protected: run `\(kind.rawValue) @e\(number)` and use the masked input")
        }
        let redacted = Redacted(text)
        return .intent(kind == .fill ? .fill(ref: number, text: redacted) : .type(ref: number, text: redacted))
    }

    private static func press(_ arguments: [String]) -> TUICommandOutcome {
        guard let key = arguments.first, arguments.count <= 2, (try? ABCore.KeyPress(parsing: key)) != nil else {
            return .failure("usage: press <key> [@eN], for example press Enter")
        }
        guard arguments.count == 2 else { return .intent(.press(key: key, ref: nil)) }
        guard let number = elementNumber(arguments.last) else {
            return .failure("usage: press <key> [@eN], for example press Enter")
        }
        return .intent(.press(key: key, ref: number))
    }

    private static func tab(_ arguments: [String]) -> TUICommandOutcome {
        guard arguments.count == 1, let text = arguments.first, let tab = try? TabID(parsing: text) else {
            return .failure("usage: tab tN")
        }
        return .intent(.switchTab(tab))
    }

    private static func elementNumber(_ text: String?) -> Int? {
        guard let text, case .element(let number)? = try? Ref(parsing: text) else { return nil }
        return number
    }
}
