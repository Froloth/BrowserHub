public import ABCore

/// What Return does on a row of the semantic tree.
public enum RowActivation: Sendable, Equatable {
    /// Nothing: the row is context, such as a heading.
    case inert
    case click
    /// Open the input. `secure` is true for a protected field; `multiline` for a textarea.
    case edit(secure: Bool, multiline: Bool)
    /// Open the inline popover of a select with these options.
    case select(options: [TUISelectOption])
}

/// One option of a select or list box.
public struct TUISelectOption: Sendable, Equatable {
    public var label: String
    public var isSelected: Bool

    public init(label: String, isSelected: Bool = false) {
        self.label = label
        self.isSelected = isSelected
    }
}

/// One line of the semantic tree: a snapshot node, flattened in document order.
public struct TreeRow: Sendable, Equatable, Identifiable {
    /// The state a snapshot gives a password field.
    public static let protectedState = "password"
    /// The state of a field that has a value the snapshot does not show.
    public static let filledState = "filled"
    /// The state of a field that takes several lines: a `<textarea>`.
    public static let multilineState = "multiline"
    /// Roles whose elements take text.
    static let editableRoles: Set<String> = ["textbox", "searchbox", "combobox", "spinbutton"]
    /// Roles whose elements offer options to pick from.
    static let choiceRoles: Set<String> = ["combobox", "listbox"]

    /// Stable while the page stays the same: the ref, or the role and name with a counter.
    public var id: String
    public var depth: Int
    public var role: String
    public var name: String
    public var ref: Ref?
    public var states: [String]
    public var value: String?
    public var level: Int?
    /// Nodes below this one that a budget left out.
    public var omitted: Int?
    /// The options of a select or list box, in order.
    public var options: [TUISelectOption] = []

    public init(id: String, depth: Int, role: String, name: String = "", ref: Ref? = nil, states: [String] = []) {
        self.id = id
        self.depth = depth
        self.role = role
        self.name = name
        self.ref = ref
        self.states = states
    }

    /// The number of the element ref, when the row has one. Frame refs take no input.
    public var elementNumber: Int? {
        if case .element(let number) = ref { return number }
        return nil
    }

    public var isProtected: Bool { states.contains(Self.protectedState) }

    public var isMultiline: Bool { states.contains(Self.multilineState) }

    public var activation: RowActivation {
        guard elementNumber != nil else { return .inert }
        if isProtected { return .edit(secure: true, multiline: false) }
        if Self.choiceRoles.contains(role.lowercased()), !options.isEmpty { return .select(options: options) }
        return Self.editableRoles.contains(role) ? .edit(secure: false, multiline: isMultiline) : .click
    }

    /// `[e2] textbox "Password" ••••`: the ref, the role, the quoted name, and what the row holds.
    /// The value of a protected field is never part of it; bullets say only that there is one.
    public var label: String {
        var text = ref.map { "[\($0.description.dropFirst())] " } ?? ""
        text += role
        if !name.isEmpty { text += " \"\(name)\"" }
        if let level { text += " [level=\(level)]" }
        if isProtected {
            text += states.contains(Self.filledState) ? " ••••" : ""
        } else if let value, !value.isEmpty {
            text += " = \(value)"
        }
        let shown = states.filter { $0 != Self.protectedState && $0 != Self.filledState }
        if !shown.isEmpty { text += " [\(shown.joined(separator: ", "))]" }
        if let omitted, omitted > 0 { text += " … \(omitted) more" }
        return text
    }
}

/// Flattens a snapshot into the rows of the tree pane.
public enum SemanticTree {
    public static func rows(of snapshot: Snapshot) -> [TreeRow] {
        var rows: [TreeRow] = []
        var seen: [String: Int] = [:]
        for node in snapshot.nodes {
            append(node, depth: 0, into: &rows, seen: &seen)
        }
        return rows
    }

    private static func append(
        _ node: SnapshotNode, depth: Int, into rows: inout [TreeRow], seen: inout [String: Int]
    ) {
        let name = TUIText.sanitized(node.name)
        var row = TreeRow(
            id: identifier(of: node, seen: &seen), depth: depth, role: TUIText.sanitized(node.role), name: name,
            ref: node.ref, states: node.states.map(TUIText.sanitized))
        row.level = node.level
        row.omitted = node.omittedChildren
        // A protected field has no value in a snapshot; dropping it here as well keeps that true
        // whatever the daemon sends.
        row.value = row.isProtected ? nil : node.value.map(TUIText.sanitized)
        if TreeRow.choiceRoles.contains(node.role.lowercased()) { row.options = options(in: node) }
        rows.append(row)
        for child in node.children {
            append(child, depth: depth + 1, into: &rows, seen: &seen)
        }
    }

    /// The options of a select or list box: its `option` descendants, also inside groups and popups.
    public static func options(in node: SnapshotNode) -> [TUISelectOption] {
        node.children.flatMap { child in
            guard child.role.lowercased() == "option" else { return options(in: child) }
            let label = TUIText.sanitized(child.name)
            return [TUISelectOption(label: label, isSelected: child.states.contains("selected"))]
        }
    }

    /// A ref names its row. A row without one is named by role and name, numbered among its equals,
    /// so the same content keeps the same identity from one snapshot to the next.
    private static func identifier(of node: SnapshotNode, seen: inout [String: Int]) -> String {
        if let ref = node.ref { return ref.description }
        let base = "\(node.role)|\(node.name)"
        let count = seen[base, default: 0]
        seen[base] = count + 1
        return "\(base)#\(count)"
    }

    /// The rows keyboard focus can land on, in order.
    public static func focusable(_ rows: [TreeRow]) -> [TreeRow] {
        rows.filter { $0.elementNumber != nil }
    }

    /// The id of the focusable row `offset` steps from `current`, kept inside the list. With no current
    /// row, a step forward lands on the first row and a step back on the last.
    public static func focusID(from current: String?, offset: Int, in rows: [TreeRow]) -> String? {
        let candidates = focusable(rows)
        guard !candidates.isEmpty else { return nil }
        guard let current, let index = candidates.firstIndex(where: { $0.id == current }) else {
            return offset >= 0 ? candidates.first?.id : candidates.last?.id
        }
        return candidates[min(max(0, index + offset), candidates.count - 1)].id
    }
}
