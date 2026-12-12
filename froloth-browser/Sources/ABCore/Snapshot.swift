public enum SnapshotMode: String, Sendable, Codable, CaseIterable {
    /// Elements a user acts on, with headings, landmarks and messages for context.
    case interactive
    /// The whole cleaned-up tree, text included.
    case full
    /// The whole page as compact Markdown, without refs.
    case text
}

public struct SnapshotOptions: Sendable, Equatable {
    public var mode: SnapshotMode
    /// Longer names are cut and end with `…`. Text nodes are not cut.
    public var maxNameLength: Int
    /// Drops content the engine reports as outside the viewport. Containers with visible content stay.
    public var viewportOnly: Bool
    /// Emits only the subtree of this node. The normalized tree must contain a node with this key.
    public var scopeKey: NodeKey?
    /// Applied by `SnapshotBudgeter.applyDepthLimit(_:to:)`, not by the normalizer.
    public var maxDepth: Int?
    /// Applied by `SnapshotBudgeter.applyTokenBudget(_:to:)`, not by the normalizer.
    public var maxTokens: Int?

    public init(
        mode: SnapshotMode = .interactive,
        maxNameLength: Int = 80,
        viewportOnly: Bool = false,
        scopeKey: NodeKey? = nil,
        maxDepth: Int? = nil,
        maxTokens: Int? = nil
    ) {
        self.mode = mode
        self.maxNameLength = maxNameLength
        self.viewportOnly = viewportOnly
        self.scopeKey = scopeKey
        self.maxDepth = maxDepth
        self.maxTokens = maxTokens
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
    public var children: [Self]
    /// Number of nodes below this one that a depth or token budget left out. Nil when nothing was left out.
    public var omittedChildren: Int?
    /// How the caller can see the left-out nodes, for example `use --scope @e4`.
    public var omittedHint: String?

    private enum CodingKeys: String, CodingKey {
        case role, name, ref, value, level, states, children, omittedChildren, omittedHint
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
        children: [Self] = []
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
        self.children = try container.decodeIfPresent([Self].self, forKey: .children) ?? []
        self.omittedChildren = try container.decodeIfPresent(Int.self, forKey: .omittedChildren)
        self.omittedHint = try container.decodeIfPresent(String.self, forKey: .omittedHint)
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
        try container.encodeIfPresent(omittedChildren, forKey: .omittedChildren)
        try container.encodeIfPresent(omittedHint, forKey: .omittedHint)
    }

    var isText: Bool { role == AXRole.text }
}

/// What changed since the previous snapshot of the same mode.
public struct SnapshotDiff: Sendable, Equatable, Codable {
    public var changed: Bool
    /// New or changed nodes, in document order. Without children unless this is the first snapshot.
    public var addedOrChanged: [SnapshotNode]
    /// Nodes of the previous snapshot that are gone or changed, without children.
    public var removed: [SnapshotNode]

    public init(changed: Bool, addedOrChanged: [SnapshotNode], removed: [SnapshotNode]) {
        self.changed = changed
        self.addedOrChanged = addedOrChanged
        self.removed = removed
    }
}

/// A snapshot as it is delivered to a caller.
public struct Snapshot: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var title: String
    /// The ref generation the refs in `nodes` belong to.
    public var generation: Int
    public var nodes: [SnapshotNode]
    /// The page as Markdown, set in `text` mode instead of `nodes`.
    public var markdown: String?
    /// Number of top-level nodes a token budget left out.
    public var omittedNodes: Int?
    /// How the caller can see what a budget left out. Set when `omittedNodes` is set or `markdown` was cut.
    public var omittedHint: String?
    public var diff: SnapshotDiff?

    private enum CodingKeys: String, CodingKey {
        case generation, tab, url, title, nodes, markdown, omittedNodes, omittedHint, diff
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
        self.markdown = try container.decodeIfPresent(String.self, forKey: .markdown)
        self.omittedNodes = try container.decodeIfPresent(Int.self, forKey: .omittedNodes)
        self.omittedHint = try container.decodeIfPresent(String.self, forKey: .omittedHint)
        self.diff = try container.decodeIfPresent(SnapshotDiff.self, forKey: .diff)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(generation, forKey: .generation)
        try container.encode(tab, forKey: .tab)
        try container.encode(url, forKey: .url)
        try container.encode(SnapshotText.normalized(title), forKey: .title)
        try container.encode(nodes, forKey: .nodes)
        try container.encodeIfPresent(markdown, forKey: .markdown)
        try container.encodeIfPresent(omittedNodes, forKey: .omittedNodes)
        try container.encodeIfPresent(omittedHint, forKey: .omittedHint)
        try container.encodeIfPresent(diff, forKey: .diff)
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
