/// Writes a cleaned-up full tree as compact Markdown for `snapshot --mode text`.
///
/// Headings become `#` lines, text runs and links join into paragraph lines, lists become nested `- `
/// items, live messages become `> [Alert] …` quotes and form controls become one-line summaries. Refs are
/// not written. A password field shows only `[password]` or `[password, filled]`, never its value.
public enum SnapshotMarkdown {
    public static func render(_ nodes: [SnapshotNode]) -> String {
        var writer = MarkdownWriter()
        writer.write(nodes)
        writer.flush()
        return writer.output
    }
}

private struct MarkdownWriter {
    private(set) var output = ""
    /// Inline pieces of the current paragraph, joined with spaces when the paragraph ends.
    private var fragments: [String] = []
    /// Number of lists around the current position.
    private var listDepth = 0
    /// True when the next line starts a list item.
    private var startsItem = false

    private static let toggles: Set<String> = ["checkbox", "radio", "switch", "menuitemcheckbox", "menuitemradio"]
    private static let pressables: Set<String> = [
        "button", "tab", "menuitem", "option", "treeitem", "disclosuretriangle"
    ]
    private static let inlineContainers: Set<String> = [
        "emphasis", "strong", "code", "mark", "deletion", "insertion", "subscript", "superscript", "time"
    ]
    private static let liveLabels = ["alert": "Alert", "alertdialog": "Alert dialog", "status": "Status"]

    mutating func write(_ nodes: [SnapshotNode]) {
        for node in nodes {
            write(node)
        }
    }

    mutating func write(_ node: SnapshotNode) {
        switch node.role {
        case AXRole.text:
            fragments.append(node.name)
        case "link":
            fragments.append("[\(Self.plainText(node))]")
        case "image", "img":
            if !node.name.isEmpty { fragments.append("[image: \(node.name)]") }
        case AXRole.heading:
            line(String(repeating: "#", count: min(max(node.level ?? 1, 1), 6)) + " " + Self.plainText(node))
        case "list":
            list(node)
        case "row":
            line("| " + node.children.map(Self.plainText).joined(separator: " | ") + " |")
        default:
            other(node)
        }
    }

    /// Ends the current paragraph.
    mutating func flush() {
        guard !fragments.isEmpty else { return }
        let text = fragments.joined(separator: " ")
        fragments = []
        emit(text)
    }

    private mutating func other(_ node: SnapshotNode) {
        if let label = Self.liveLabels[node.role] {
            line("> [\(label)] " + Self.plainText(node))
        } else if AXRole.interactive.contains(node.role) {
            line(Self.control(node))
        } else if node.children.isEmpty {
            if !node.name.isEmpty { fragments.append(node.name) }
        } else if Self.inlineContainers.contains(node.role) {
            write(node.children)
        } else {
            flush()
            write(node.children)
            flush()
        }
    }

    private mutating func list(_ node: SnapshotNode) {
        flush()
        listDepth += 1
        for item in node.children {
            startsItem = true
            write(item.role == "listitem" ? item.children : [item])
            flush()
            startsItem = false
        }
        listDepth -= 1
    }

    private mutating func line(_ text: String) {
        flush()
        emit(text)
    }

    private mutating func emit(_ text: String) {
        if listDepth > 0 {
            output += String(repeating: "  ", count: listDepth - 1) + (startsItem ? "- " : "  ")
            startsItem = false
        }
        output += text + "\n"
    }

    private static func control(_ node: SnapshotNode) -> String {
        let states = Set(node.states)
        if toggles.contains(node.role) {
            let mark = states.contains("checked") ? "[x]" : states.contains("mixed") ? "[-]" : "[ ]"
            return "\(mark) \(node.name)"
        }
        if pressables.contains(node.role) {
            return "[\(node.role): \(node.name)]"
        }
        var detail = node.role
        if states.contains("password") {
            detail = states.contains("filled") ? "password, filled" : "password"
        } else if let value = node.value {
            detail += ": \(value)"
        }
        return node.name.isEmpty ? "[\(detail)]" : "\(node.name): [\(detail)]"
    }

    /// The node's name, or the text below it when it has no name.
    private static func plainText(_ node: SnapshotNode) -> String {
        guard node.name.isEmpty else { return node.name }
        return node.children.map(plainText).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
