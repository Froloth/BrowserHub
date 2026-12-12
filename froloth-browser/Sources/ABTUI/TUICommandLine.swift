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
    /// Draw the pixel view with another image protocol. `force` draws Kitty images even when the
    /// terminal does not look able to show them.
    case graphics(TerminalGraphicsProtocol, force: Bool)
    /// Show the overlay that lists every key and command.
    case help
    /// Turn reader focus mode on or off; nil toggles it.
    case focus(Bool?)
    /// Draw reader images in slots or as one line; nil toggles between `auto` and `off`.
    case images(ReaderImageMode?)
}

/// Parses the `:` command line. Pure: it reads the state and changes nothing.
public enum TUICommandLine {
    /// The status of an empty command line: short enough for the prompt line of an 80-column terminal.
    public static let emptyCommandHint = "type a command or :help (? for keys)"
    public static let tabUsage = "usage: tab tN | tab new [url] | tab close [tN]"
    public static let graphicsUsage = "usage: graphics kitty [--force] | half-block"
    public static let focusUsage = "usage: focus [on|off|toggle]"
    public static let imagesUsage = "usage: images [auto|half-block|off]"

    private static let simple: [String: BrowserTUIIntent] = [
        "q": .quit, "quit": .quit, "exit": .quit,
        "t": .takeover, "takeover": .takeover,
        "h": .handback, "handback": .handback,
        "r": .refresh, "refresh": .refresh, "snapshot": .refresh,
        "back": .back, "forward": .forward, "reload": .reload,
        "pixel": .setMode(.pixel), "semantic": .setMode(.semantic), "reader": .setMode(.reader)
    ]
    private static let focusArguments: [String: Bool?] = ["on": true, "off": false, "toggle": nil]
    private static let imageModes: [String: ReaderImageMode] = [
        "auto": .auto, "half-block": .halfBlock, "halfblock": .halfBlock, "half": .halfBlock, "off": .off
    ]
    private static let graphicsNames: [String: TerminalGraphicsProtocol] = [
        "kitty": .kitty, "half": .halfBlock, "half-block": .halfBlock, "halfblock": .halfBlock
    ]

    /// `searchTemplate` is where `open` sends text that is no address, with `%s` for the query.
    public static func parse(
        _ line: String, rows: [TreeRow], searchTemplate: String = OmniboxResolver.defaultSearchTemplate
    ) -> TUICommandOutcome {
        let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let verb = words.first?.lowercased() else { return .failure(emptyCommandHint) }
        let arguments = Array(words.dropFirst())
        if let intent = simple[verb] {
            return arguments.isEmpty ? .intent(intent) : .failure("\(verb) takes no argument")
        }
        switch verb {
        case "open", "goto": return open(arguments, searchTemplate: searchTemplate)
        case "click": return click(arguments)
        case "fill": return edit(.fill, arguments, rows: rows)
        case "type": return edit(.type, arguments, rows: rows)
        case "press": return press(arguments)
        case "tab": return tab(arguments)
        default: return scene(verb, arguments)
        }
    }

    /// The commands that change only the scene: the logs, find in page, the image protocol, help, focus
    /// mode and inline images.
    private static func scene(_ verb: String, _ arguments: [String]) -> TUICommandOutcome {
        switch verb {
        case "logs":
            return arguments.isEmpty ? .toggleLogs : .failure("logs takes no argument")
        case "find":
            let query = arguments.joined(separator: " ")
            return query.isEmpty ? .failure("usage: find <text>") : .find(query)
        case "graphics":
            return graphics(arguments)
        case "help":
            return arguments.isEmpty ? .help : .failure("help takes no argument")
        case "focus":
            return focus(arguments)
        case "images":
            guard arguments.count <= 1 else { return .failure(imagesUsage) }
            guard let setting = arguments.first?.lowercased() else { return .images(nil) }
            return imageModes[setting].map { .images($0) } ?? .failure(imagesUsage)
        default:
            return .failure("unknown command \(TUIText.clipped(verb, to: 24)) · :help lists commands")
        }
    }

    /// `focus`, `focus on`, `focus off` or `focus toggle`.
    private static func focus(_ arguments: [String]) -> TUICommandOutcome {
        guard arguments.count <= 1 else { return .failure(focusUsage) }
        guard let setting = arguments.first.map({ $0.lowercased() }) else { return .focus(nil) }
        return focusArguments[setting].map { .focus($0) } ?? .failure(focusUsage)
    }

    /// `graphics kitty`, `graphics kitty --force` or `graphics half-block`.
    private static func graphics(_ arguments: [String]) -> TUICommandOutcome {
        guard let name = arguments.first.flatMap({ graphicsNames[$0.lowercased()] }) else {
            return .failure(graphicsUsage)
        }
        let flags = arguments.dropFirst().map { $0.lowercased() }
        if flags.isEmpty { return .graphics(name, force: false) }
        guard name == .kitty, flags == ["--force"] else { return .failure(graphicsUsage) }
        return .graphics(.kitty, force: true)
    }

    /// A URL typed by a person: `http`, `https` or `about:blank`, and a bare host as `https`.
    public static func pageURL(_ text: String) -> PageURL? {
        let candidates = text.contains("://") || text == "about:blank" ? [text] : [text, "https://" + text]
        return candidates.lazy.compactMap { try? PageURL(parsing: $0) }.first
    }

    /// `open <url>` goes to the address; `open <words>` searches for them, as the address bar of a web
    /// browser does.
    private static func open(_ arguments: [String], searchTemplate: String) -> TUICommandOutcome {
        switch OmniboxResolver.resolve(arguments.joined(separator: " "), searchTemplate: searchTemplate) {
        case .url(let url), .search(let url): .intent(.navigate(url))
        case .invalid(let message): .failure(message)
        }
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
            return .edit(TUIEditor(ref: number, label: label, kind: kind, isSecure: isSecure, role: row?.role ?? ""))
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

    /// `tab tN` switches, `tab new [url]` opens and `tab close [tN]` closes a tab.
    private static func tab(_ arguments: [String]) -> TUICommandOutcome {
        guard let first = arguments.first, arguments.count <= 2 else { return .failure(tabUsage) }
        let operand = arguments.dropFirst().first
        switch first.lowercased() {
        case "new":
            return newTab(operand)
        case "close":
            return closeTab(operand)
        default:
            guard operand == nil, let tab = try? TabID(parsing: first) else { return .failure(tabUsage) }
            return .intent(.switchTab(tab))
        }
    }

    private static func newTab(_ text: String?) -> TUICommandOutcome {
        guard let text else { return .intent(.newTab(url: nil)) }
        guard let url = pageURL(text) else { return .failure("not an http or https URL") }
        return .intent(.newTab(url: url))
    }

    private static func closeTab(_ text: String?) -> TUICommandOutcome {
        guard let text else { return .intent(.closeTab(nil)) }
        guard let tab = try? TabID(parsing: text) else { return .failure(tabUsage) }
        return .intent(.closeTab(tab))
    }

    private static func elementNumber(_ text: String?) -> Int? {
        guard let text, case .element(let number)? = try? Ref(parsing: text) else { return nil }
        return number
    }
}
