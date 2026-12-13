import Foundation

/// Where `browserctl` sends its command-line words (BH-7.4b, option A).
///
/// - `browserctl browser <action>` and the `--batch` / leading `--engine` / `--backend` / `--browser` forms run the `browser`
///   tool. Its errors exit 1, usage errors exit 64.
/// - Every other word is an automated Chrome command at the top level, with exit codes 2–10.
/// - Words that mix the two forms are refused with a hint to the right one.
public enum CommandLineRoute: Equatable {
    case help
    case daemon
    case status
    case mcp
    /// Words for the `browser` tool (`browser` itself removed), including the `--batch` forms.
    case browser([String])
    /// Words for the automated Chrome commands.
    case automatedChrome([String])
    /// A refused call: the message and its exit status.
    case usage(String, status: Int32)

    /// The `browser` tool actions that have no top-level command of the same name.
    public static let browserOnlyActions: Set<String> = [
        "tabs", "navigate", "select_tab", "close_tab", "page", "key", "js", "response_body", "cookies", "quit",
    ]

    public static func resolve(_ words: [String]) -> CommandLineRoute {
        guard let first = words.first else { return .help }
        switch first {
        case "--help", "-h": return .help
        case "help" where words.count == 1: return .help
        case "daemon" where words.count == 1: return .daemon
        case "status" where words.count == 1: return .status
        case "mcp" where words.count == 1: return .mcp
        case "--batch", "--engine", "--backend", "--browser": return browserRoute(words)
        case "browser": return browserRoute(Array(words.dropFirst()))
        default: break
        }
        if browserOnlyActions.contains(first) {
            return .usage(
                "\(first) is a browser tool action: run `browserctl browser \(words.joined(separator: " "))`.",
                status: 2)
        }
        if ["click", "fill"].contains(first), let target = firstPositional(words.dropFirst()), Int(target) != nil {
            return .usage(
                "Element numbers come from `browserctl browser page`; "
                    + "run `browserctl browser \(words.filter { $0 != "--json" }.joined(separator: " "))`, "
                    + "or use an @eN ref from `browserctl snapshot`.",
                status: 2)
        }
        return .automatedChrome(words)
    }

    private static func browserRoute(_ words: [String]) -> CommandLineRoute {
        if words.isEmpty || words.contains("--help") || words.contains("-h") { return .help }
        if let action = words.first, ["click", "fill"].contains(action),
           let target = firstPositional(words.dropFirst()), target.hasPrefix("@") {
            return .usage(
                "\(target) is a ref from `browserctl snapshot`: run `browserctl \(words.joined(separator: " "))`, "
                    + "or use the element number from `browserctl browser page`.",
                status: 64)
        }
        return .browser(words)
    }

    /// The first word that is neither an option nor an option's value.
    private static func firstPositional(_ words: ArraySlice<String>) -> String? {
        var index = words.startIndex
        while index < words.endIndex {
            let word = words[index]
            if word.hasPrefix("--") {
                index += word.contains("=") || ["--read", "--json"].contains(word) ? 1 : 2
                continue
            }
            return word
        }
        return nil
    }
}
