public enum SnapshotMode: String, Sendable, CaseIterable {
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
public struct SnapshotNode: Sendable, Equatable {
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

    var isText: Bool { role == AXRole.text }
}

/// A snapshot as it is delivered to a caller.
public struct Snapshot: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var title: String
    /// The ref generation the refs in `nodes` belong to.
    public var generation: Int
    public var nodes: [SnapshotNode]

    public init(tab: String, url: String, title: String, generation: Int, nodes: [SnapshotNode]) {
        self.tab = tab
        self.url = url
        self.title = title
        self.generation = generation
        self.nodes = nodes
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
