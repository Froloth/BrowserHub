public enum SnapshotMode: String, Sendable, Codable, CaseIterable {
    /// Elements a user acts on, with headings, landmarks and messages for context.
    case interactive
    /// The whole cleaned-up tree, text included.
    case full
}

public struct SnapshotOptions: Sendable, Equatable {
    public var mode: SnapshotMode
    /// Longer names are cut and end with `…`. Text nodes are not cut.
    public var maxNameLength: Int

    public init(mode: SnapshotMode = .interactive, maxNameLength: Int = 80) {
        self.mode = mode
        self.maxNameLength = maxNameLength
    }
}

/// One node of a cleaned-up accessibility tree.
public struct SnapshotNode: Sendable, Equatable, Codable {
    public var role: String
    /// The accessible name, or the text itself for a `text` node. Whitespace is already normalized.
    public var name: String
    public var value: String?
    public var level: Int?
    /// State flags in a fixed order, for example `checked` or `disabled`.
    public var states: [String]
    /// Identity of the DOM node. Nil when the engine did not report one; such a node gets no ref.
    public var key: NodeKey?
    /// True when a user acts on this node.
    public var isInteractive: Bool
    /// Set by `RefTable.assign(to:)`.
    public var ref: Ref?
    public var children: [SnapshotNode]

    private enum CodingKeys: String, CodingKey {
        case role, name, ref, value, level, states, children
    }

    public init(
        role: String,
        name: String = "",
        value: String? = nil,
        level: Int? = nil,
        states: [String] = [],
        key: NodeKey? = nil,
        isInteractive: Bool = false,
        ref: Ref? = nil,
        children: [SnapshotNode] = []
    ) {
        self.role = role
        self.name = name
        self.value = value
        self.level = level
        self.states = states
        self.key = key
        self.isInteractive = isInteractive
        self.ref = ref
        self.children = children
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decode(String.self, forKey: .role)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        if let refText = try container.decodeIfPresent(String.self, forKey: .ref) {
            self.ref = try Ref(parsing: refText)
        } else {
            self.ref = nil
        }
        self.value = try container.decodeIfPresent(String.self, forKey: .value)
        self.level = try container.decodeIfPresent(Int.self, forKey: .level)
        self.states = try container.decodeIfPresent([String].self, forKey: .states) ?? []
        self.key = nil
        self.isInteractive = self.ref != nil
        self.children = try container.decodeIfPresent([SnapshotNode].self, forKey: .children) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if !name.isEmpty { try container.encode(name, forKey: .name) }
        if let ref { try container.encode(ref.description, forKey: .ref) }
        try container.encodeIfPresent(value, forKey: .value)
        try container.encodeIfPresent(level, forKey: .level)
        if !states.isEmpty { try container.encode(states, forKey: .states) }
        if !children.isEmpty { try container.encode(children, forKey: .children) }
    }

    var isText: Bool { role == AXRole.text }
}

/// A snapshot as it is delivered to a caller.
public struct Snapshot: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var title: String
    /// The ref generation the refs in `nodes` belong to.
    public var generation: Int
    public var nodes: [SnapshotNode]

    private enum CodingKeys: String, CodingKey {
        case generation, tab, url, title, nodes
    }

    public init(tab: String, url: String, title: String, generation: Int, nodes: [SnapshotNode]) {
        self.tab = tab
        self.url = url
        self.title = title
        self.generation = generation
        self.nodes = nodes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.generation = try container.decode(Int.self, forKey: .generation)
        self.tab = try container.decode(String.self, forKey: .tab)
        self.url = try container.decode(String.self, forKey: .url)
        self.title = try container.decode(String.self, forKey: .title)
        self.nodes = try container.decode([SnapshotNode].self, forKey: .nodes)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(generation, forKey: .generation)
        try container.encode(tab, forKey: .tab)
        try container.encode(url, forKey: .url)
        try container.encode(SnapshotText.normalized(title), forKey: .title)
        try container.encode(nodes, forKey: .nodes)
    }
}

/// Text cleanup shared by the normalizer and the renderers.
enum SnapshotText {
    /// Turns every run of whitespace into one space, trims the ends and removes control characters.
    ///
    /// Page content is untrusted. After this step it cannot contain a line break, so it cannot forge
    /// snapshot lines, and it cannot contain an escape character, so it cannot drive a terminal.
    static func normalized(_ text: String) -> String {
        var result = ""
        var pendingSpace = false
        for character in text {
            if character.isWhitespace {
                pendingSpace = !result.isEmpty
            } else if character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                continue
            } else {
                if pendingSpace {
                    result.append(" ")
                    pendingSpace = false
                }
                result.append(character)
            }
        }
        return result
    }

    static func truncated(_ text: String, to limit: Int) -> String {
        guard limit > 0, text.count > limit else { return text }
        return text.prefix(limit) + "…"
    }

    static func withoutSpaces(_ text: String) -> String {
        text.filter { $0 != " " }
    }
}
