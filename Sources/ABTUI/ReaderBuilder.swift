import ABCore

/// Turns snapshot nodes into reader blocks. Text runs and links that sit side by side become one
/// paragraph; everything else starts a block of its own.
struct ReaderBuilder {
    /// Roles that are blocks of their own kind.
    private enum Special {
        case heading
        case list
        case table
        case alert
        case image
        case paragraph
        case frame
    }

    private static let specials: [String: Special] = [
        "heading": .heading, "list": .list, "table": .table, "grid": .table, "treegrid": .table,
        "alert": .alert, "alertdialog": .alert, "status": .alert, "image": .image, "img": .image,
        "paragraph": .paragraph, "iframe": .frame
    ]
    private static let fieldRoles: Set<String> = ["textbox", "searchbox", "combobox", "spinbutton"]
    private static let toggleRoles: Set<String> = ["checkbox", "radio", "switch", "menuitemcheckbox", "menuitemradio"]
    private static let emptyField = "________"

    private(set) var blocks: [ReaderBlock] = []
    private var runs: [String] = []
    private var runRefs: [Int] = []

    // MARK: - Flow

    /// Reads `nodes` in order: inline runs gather into one block of `kind`, other nodes become blocks.
    mutating func flow(_ nodes: [SnapshotNode], as kind: ReaderBlock.Kind) {
        for node in nodes {
            if Self.isInline(node) {
                let text = Self.inlineText(node)
                if !text.isEmpty { runs.append(text) }
                runRefs += Self.refs(in: node)
            } else {
                flush(as: kind)
                block(node, in: kind)
            }
        }
        flush(as: kind)
    }

    private mutating func flush(as kind: ReaderBlock.Kind) {
        defer {
            runs = []
            runRefs = []
        }
        guard !runs.isEmpty else { return }
        append(kind, text: Self.join(runs), refs: runRefs)
    }

    private mutating func append(_ kind: ReaderBlock.Kind, text: String, refs: [Int] = []) {
        guard !text.isEmpty else { return }
        blocks.append(ReaderBlock(id: "b\(blocks.count)", kind: kind, text: text, refs: refs))
    }

    private mutating func block(_ node: SnapshotNode, in context: ReaderBlock.Kind) {
        if let kind = Self.specials[node.role.lowercased()] {
            handle(kind, node, in: context)
        } else if case .element(let number)? = node.ref {
            append(.control, text: Self.control(node, number: number), refs: [number])
        } else if node.children.isEmpty {
            append(context, text: Self.clean(node.name))
        } else {
            flow(node.children, as: context)
        }
    }

    private mutating func handle(_ special: Special, _ node: SnapshotNode, in context: ReaderBlock.Kind) {
        switch special {
        case .heading:
            append(.heading(level: node.level ?? 1), text: Self.inlineText(node), refs: Self.refs(in: node))
        case .list:
            list(node, depth: Self.depth(below: context))
        case .table:
            if Self.isLayoutTable(node) {
                flow(node.children, as: context)
            } else {
                for row in Self.tableRows(in: node) {
                    let cells = row.children.map(Self.inlineText)
                    append(.tableRow, text: "│ " + cells.joined(separator: " │ ") + " │", refs: Self.refs(in: row))
                }
            }
        case .alert:
            append(.alert, text: Self.inlineText(node), refs: Self.refs(in: node))
        case .image:
            append(.image, text: "[image: \(node.name.isEmpty ? "no description" : Self.clean(node.name))]")
        case .paragraph:
            flow(node.children, as: context)
        case .frame:
            append(.image, text: "[frame: \(Self.clean(node.name))]")
            flow(node.children, as: context)
        }
    }

    private mutating func list(_ node: SnapshotNode, depth: Int) {
        for item in node.children {
            switch item.role.lowercased() {
            case "listitem" where item.children.isEmpty:
                append(.listItem(depth: depth), text: Self.clean(item.name))
            case "listitem":
                flow(item.children, as: .listItem(depth: depth))
            case "list":
                list(item, depth: depth + 1)
            default:
                flow([item], as: .listItem(depth: depth))
            }
        }
    }

    // MARK: - Text

    static func clean(_ text: String) -> String {
        TUIText.sanitized(text)
    }

    private static func depth(below context: ReaderBlock.Kind) -> Int {
        if case .listItem(let depth) = context { return depth + 1 }
        return 0
    }

    /// Text and links read in a line. A form control is a block of its own.
    private static func isInline(_ node: SnapshotNode) -> Bool {
        switch node.role.lowercased() {
        case "text", "statictext", "link": true
        default: false
        }
    }

    /// The text of a node and everything inside it, with each link's ref after its title.
    static func inlineText(_ node: SnapshotNode) -> String {
        let name = clean(node.name)
        if case .element(let number)? = node.ref {
            return node.role.lowercased() == "link" ? "\(name) [e\(number)]" : control(node, number: number)
        }
        guard !node.children.isEmpty else { return name }
        let inner = join(node.children.map(inlineText))
        return inner.isEmpty ? name : inner
    }

    private static let noSpaceBefore: Set<Character> = [
        ",", ".", ";", ":", "!", "?", ")", "]", "}", "%", "”", "’", "。", "、", "，", "．", "！", "？", "）", "】", "」", "』"
    ]
    private static let noSpaceAfter: Set<Character> = ["(", "[", "{", "“", "‘", "（", "【", "「", "『"]

    /// Joins inline fragments with one space, except that no space goes before closing punctuation or after
    /// opening punctuation. A space before a Korean or other CJK letter stays.
    static func join(_ fragments: [String]) -> String {
        var result = ""
        for next in fragments where !next.isEmpty {
            if let last = result.last, let first = next.first,
               !noSpaceBefore.contains(first), !noSpaceAfter.contains(last) {
                result += " "
            }
            result += next
        }
        return result
    }

    static func refs(in node: SnapshotNode) -> [Int] {
        var numbers: [Int] = []
        if case .element(let number)? = node.ref { numbers.append(number) }
        return numbers + node.children.flatMap(refs(in:))
    }

    /// `[e1] Email: ada@example.test`, `[e2] Password: ••••`, `[x] [e3] Remember me`, `[ Sign in · e4 ]`.
    static func control(_ node: SnapshotNode, number: Int) -> String {
        let role = node.role.lowercased()
        let name = node.name.isEmpty ? role : clean(node.name)
        let suffix = node.states.contains("disabled") ? " (disabled)" : ""
        if fieldRoles.contains(role) || node.states.contains(TreeRow.protectedState) {
            return "[e\(number)] \(name): \(fieldValue(node))" + suffix
        }
        if toggleRoles.contains(role) {
            let mark = node.states.contains("checked") ? "[x]" : "[ ]"
            return "\(mark) [e\(number)] \(name)" + suffix
        }
        switch role {
        case "button": return "[ \(name) · e\(number) ]" + suffix
        case "link": return "\(name) [e\(number)]" + suffix
        default:
            let value = node.value.map { " = " + clean($0) } ?? ""
            return "[e\(number)] \(name) (\(clean(role)))\(value)" + suffix
        }
    }

    /// What a field holds. A protected field shows only whether it holds something.
    private static func fieldValue(_ node: SnapshotNode) -> String {
        if node.states.contains(TreeRow.protectedState) {
            return node.states.contains(TreeRow.filledState) ? "••••" : emptyField
        }
        guard let value = node.value, !value.isEmpty else { return emptyField }
        return clean(value)
    }

    // MARK: - Markdown

    /// The blocks of a text-mode snapshot: `#` headings, `-` list items, and paragraphs.
    static func blocks(markdown: String) -> [ReaderBlock] {
        var builder = Self()
        for raw in markdown.split(separator: "\n") {
            let line = clean(String(raw))
            let trimmed = line.drop { $0 == " " }
            let indent = (line.count - trimmed.count) / 2
            if trimmed.hasPrefix("#") {
                let marks = trimmed.prefix { $0 == "#" }
                let title = trimmed.dropFirst(marks.count).drop { $0 == " " }
                builder.append(.heading(level: marks.count), text: String(title))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                builder.append(.listItem(depth: indent), text: String(trimmed.dropFirst(2)))
            } else {
                builder.append(.prose, text: String(trimmed))
            }
        }
        return builder.blocks
    }
}
