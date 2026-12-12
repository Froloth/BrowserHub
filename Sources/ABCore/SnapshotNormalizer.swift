/// Turns the raw accessibility trees of a tab into one cleaned-up tree.
///
/// The result depends only on the input: the same trees give the same nodes in the same order.
public enum SnapshotNormalizer {
    /// The cleaned-up tree. With a `scopeKey` that names no node of the tree the result is empty; use
    /// `normalizeScoped(_:options:)` to tell that case apart.
    public static func normalize(_ raw: RawSnapshot, options: SnapshotOptions = SnapshotOptions()) -> [SnapshotNode] {
        normalizeScoped(raw, options: options) ?? []
    }

    /// Like `normalize(_:options:)`, but nil when `options.scopeKey` names no node of the cleaned-up tree.
    ///
    /// The scope is looked up in the whole tree before the interactive view runs, so a scope root that the
    /// interactive view would fold away is still found. The scope root itself is always kept.
    public static func normalizeScoped(_ raw: RawSnapshot, options: SnapshotOptions) -> [SnapshotNode]? {
        var builder = Builder(raw: raw, viewportOnly: options.viewportOnly)
        var nodes = builder.content(of: raw.main)
        if let scopeKey = options.scopeKey {
            guard var root = node(withKey: scopeKey, in: nodes) else { return nil }
            if options.mode == .interactive {
                root.children = interactiveView(of: root.children)
            }
            nodes = [root]
        } else if options.mode == .interactive {
            nodes = interactiveView(of: nodes)
        }
        // Names are cut last, so every comparison above sees whole names.
        return withShortNames(nodes, limit: options.maxNameLength)
    }

    private static func node(withKey key: NodeKey, in nodes: [SnapshotNode]) -> SnapshotNode? {
        for node in nodes {
            if node.key == key { return node }
            if let found = self.node(withKey: key, in: node.children) { return found }
        }
        return nil
    }

    private static func withShortNames(_ nodes: [SnapshotNode], limit: Int) -> [SnapshotNode] {
        nodes.map { node in
            var node = node
            if !node.isText {
                node.name = SnapshotText.truncated(node.name, to: limit)
            }
            node.children = withShortNames(node.children, limit: limit)
            return node
        }
    }

    /// Keeps what a user acts on and the least context needed to tell those elements apart.
    static func interactiveView(of nodes: [SnapshotNode]) -> [SnapshotNode] {
        var result: [SnapshotNode] = []
        for var node in nodes where !node.isText {
            if AXRole.live.contains(node.role) {
                result.append(node)
                continue
            }
            node.children = interactiveView(of: node.children)
            let isContainer =
                AXRole.landmarks.contains(node.role) || node.role == AXRole.iframe
                || (AXRole.namedGroups.contains(node.role) && !node.name.isEmpty)
            if node.isInteractive || node.role == AXRole.heading || (isContainer && !node.children.isEmpty) {
                result.append(node)
            } else {
                result += node.children
            }
        }
        return result
    }
}

private struct Builder {
    private let framesByOwner: [NodeKey: RawFrame]
    private let viewportOnly: Bool
    /// A frame is emitted once, which also stops frames that claim to contain each other.
    private var emittedDocuments: Set<FrameDocument> = []

    init(raw: RawSnapshot, viewportOnly: Bool) {
        self.viewportOnly = viewportOnly
        var owned: [NodeKey: RawFrame] = [:]
        for frame in raw.childFrames {
            if let owner = frame.owner, owned[owner] == nil {
                owned[owner] = frame
            }
        }
        self.framesByOwner = owned
    }

    mutating func content(of frame: RawFrame) -> [SnapshotNode] {
        guard emittedDocuments.insert(frame.document).inserted else { return [] }
        var index: [String: RawAXNode] = [:]
        for node in frame.nodes where index[node.id] == nil {
            index[node.id] = node
        }
        guard let root = index[frame.rootID] else { return [] }
        var scope = FrameScope(document: frame.document, index: index, visited: [root.id])
        return Self.withoutEchoedText(childNodes(of: root, in: &scope))
    }

    /// Per-frame state. `visited` makes every node appear once, so a malformed tree with a cycle ends.
    private struct FrameScope {
        let document: FrameDocument
        let index: [String: RawAXNode]
        var visited: Set<String>
    }

    /// Text nodes that follow each other under one parent are one run of text.
    private struct TextRun {
        var text = ""
        /// The DOM node of the first text node in the run that has one.
        var backendNodeID: Int?

        mutating func flush(parent: RawAXNode, document: FrameDocument, into result: inout [SnapshotNode]) {
            let normalized = SnapshotText.normalized(text)
            if !normalized.isEmpty {
                let key = (backendNodeID ?? parent.backendNodeID).map { backendNodeID in
                    NodeKey(document: document, backendNodeID: backendNodeID)
                }
                result.append(SnapshotNode(role: AXRole.text, name: normalized, key: key))
            }
            self = Self()
        }
    }

    private mutating func childNodes(of parent: RawAXNode, in scope: inout FrameScope) -> [SnapshotNode] {
        var result: [SnapshotNode] = []
        var run = TextRun()
        for id in parent.childIDs {
            guard let child = scope.index[id], scope.visited.insert(id).inserted else { continue }
            if AXRole.dropped.contains(child.role) { continue }
            if child.role == AXRole.lineBreak {
                run.text += "\n"
            } else if child.role == AXRole.text {
                if !child.isIgnored, !(viewportOnly && child.inViewport == false) {
                    run.text += child.name
                    run.backendNodeID = run.backendNodeID ?? child.backendNodeID
                }
            } else {
                run.flush(parent: parent, document: scope.document, into: &result)
                result += normalize(child, in: &scope)
            }
        }
        run.flush(parent: parent, document: scope.document, into: &result)
        return result
    }

    private mutating func normalize(_ node: RawAXNode, in scope: inout FrameScope) -> [SnapshotNode] {
        let key = node.backendNodeID.map { NodeKey(document: scope.document, backendNodeID: $0) }
        var children: [SnapshotNode]
        if node.role == AXRole.iframe, !node.isIgnored, let key, let frame = framesByOwner[key] {
            children = content(of: frame)
        } else {
            children = childNodes(of: node, in: &scope)
        }

        let isFocusable = node.properties["focusable"] == "true"
        if node.isIgnored || (AXRole.transparent.contains(node.role) && !isFocusable) {
            return children
        }

        let name = SnapshotText.normalized(node.name)
        let normalizedValue = node.isProtected
            ? nil
            : node.value.map(SnapshotText.normalized).flatMap { $0.isEmpty ? nil : $0 }
        if node.isProtected {
            // Chrome puts masked bullets in a protected field's UA shadow text; never expose child text.
            children = []
        } else {
            let echoedValue = (node.role == "textbox" || node.role == "searchbox") ? (normalizedValue ?? "") : ""
            children = Self.withoutEchoedText(children, parentName: name, parentValue: echoedValue)
        }

        var result = SnapshotNode(role: node.role, name: name, key: key)
        result.isInteractive = AXRole.interactive.contains(node.role) || isFocusable
        result.level = node.properties["level"].flatMap { Int($0) }
        result.states = Self.states(of: node)
        result.value = normalizedValue
        result.children = children

        if viewportOnly, node.inViewport == false, children.isEmpty {
            return []
        }
        let isPlain = name.isEmpty && result.value == nil && !result.isInteractive && node.role != AXRole.iframe
        if isPlain, children.isEmpty {
            return []
        }
        if isPlain, children.count == 1, result.states.isEmpty, AXRole.collapsible.contains(node.role) {
            return children
        }
        return [result]
    }

    /// State flags in the order they are rendered.
    private static func states(of node: RawAXNode) -> [String] {
        let properties = node.properties
        var states: [String] = []
        if node.isProtected {
            states.append("password")
            if !(node.value ?? "").isEmpty { states.append("filled") }
        }
        if let checked = checkedStates[properties["checked"] ?? ""] { states.append(checked) }
        states += flagStates(properties, flags: ["pressed", "selected"])
        if let expanded = expandedStates[properties["expanded"] ?? ""] { states.append(expanded) }
        states += flagStates(properties, flags: ["disabled", "readonly", "required", "multiline"])
        if let invalid = properties["invalid"], invalid != "false" { states.append("invalid") }
        states += flagStates(properties, flags: ["focused"])
        return states
    }

    private static let checkedStates = ["true": "checked", "mixed": "mixed"]
    private static let expandedStates = ["true": "expanded", "false": "collapsed"]

    /// Each flag whose property is exactly `true`, named as the property, in the given order.
    private static func flagStates(_ properties: [String: String], flags: [String]) -> [String] {
        flags.filter { properties[$0] == "true" }
    }

    /// Removes text that only repeats a name or textbox value the caller already sees.
    private static func withoutEchoedText(
        _ nodes: [SnapshotNode],
        parentName: String = "",
        parentValue: String = ""
    ) -> [SnapshotNode] {
        if !nodes.isEmpty, nodes.allSatisfy(\.isText) {
            let joined = SnapshotText.withoutSpaces(nodes.map(\.name).joined())
            if (!parentName.isEmpty && joined == SnapshotText.withoutSpaces(parentName))
                || (!parentValue.isEmpty && joined == SnapshotText.withoutSpaces(parentValue)) {
                return []
            }
        }
        return nodes.indices.compactMap { index in
            let node = nodes[index]
            guard node.isText else { return node }
            let previous = index > nodes.startIndex ? nodes[index - 1] : nil
            let next = index + 1 < nodes.endIndex ? nodes[index + 1] : nil
            let isEcho = [previous, next].contains { neighbour in
                guard let neighbour, !neighbour.isText else { return false }
                return neighbour.name == node.name
            }
            return isEcho ? nil : node
        }
    }
}
