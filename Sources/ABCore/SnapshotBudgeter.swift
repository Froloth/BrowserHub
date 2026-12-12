/// Cuts a snapshot down to a depth or to a size budget, and says on every cut how to see the rest.
///
/// Every cut is counted: the nodes that are emitted plus the counts on the `… N more` lines equal the
/// nodes before the cut, as `countSubtree(_:)` counts them.
public enum SnapshotBudgeter {
    /// Bytes of rendered text one token stands for. Fixed, so the same budget always cuts the same way.
    public static let bytesPerToken = 4

    /// Nodes in `nodes` and below them, including nodes an earlier cut already left out.
    public static func countSubtree(_ nodes: [SnapshotNode]) -> Int {
        nodes.reduce(0) { $0 + weight(of: $1) }
    }

    /// Keeps `maxDepth` levels; top-level nodes are at depth 1. A node at the last level keeps the number of
    /// nodes below it in `omittedChildren`. Call `withDepthHints(_:)` once refs are assigned.
    public static func applyDepthLimit(_ maxDepth: Int, to nodes: [SnapshotNode]) -> [SnapshotNode] {
        limited(nodes, depth: 1, maxDepth: maxDepth)
    }

    /// Fills `omittedHint` on depth cuts: `use --scope @eN` when the node has a ref, else `increase --depth`.
    public static func withDepthHints(_ nodes: [SnapshotNode]) -> [SnapshotNode] {
        nodes.map { node in
            var node = node
            if node.omittedChildren != nil, node.omittedHint == nil {
                node.omittedHint = node.ref.map { "use --scope \($0)" } ?? SnapshotRenderer.depthHint
            }
            node.children = withDepthHints(node.children)
            return node
        }
    }

    /// Cuts the snapshot so its text form takes at most `maxTokens * bytesPerToken` bytes.
    ///
    /// Tree snapshots keep the longest run of nodes in document order that fits, together with the
    /// `… N more` lines for what follows. Markdown is cut at a line end, or inside the first line when even
    /// that does not fit. The header line is never cut, so a budget smaller than the header is exceeded.
    public static func applyTokenBudget(_ maxTokens: Int, to snapshot: Snapshot) -> Snapshot {
        let (product, overflow) = max(maxTokens, 0).multipliedReportingOverflow(by: bytesPerToken)
        let maxBytes = overflow ? Int.max : product
        guard SnapshotRenderer.text(snapshot).utf8.count > maxBytes else { return snapshot }
        var result = snapshot
        if let markdown = snapshot.markdown {
            let available = maxBytes - SnapshotRenderer.header(snapshot).utf8.count
                - SnapshotRenderer.truncationLine(hint: SnapshotRenderer.tokenHint).utf8.count
            result.markdown = trimmedLines(markdown, toBytes: available)
            result.omittedHint = SnapshotRenderer.tokenHint
            return result
        }
        let headerBytes = SnapshotRenderer.header(snapshot).utf8.count
        if let diff = snapshot.diff {
            let roots = diff.removed.map { ($0, Character("-")) } + diff.addedOrChanged.map { ($0, Character("+")) }
            let cut = ForestCut(roots: roots).cut(toBytes: maxBytes - headerBytes)
            let removedKept = min(cut.kept.count, diff.removed.count)
            result.diff?.removed = Array(cut.kept.prefix(removedKept))
            result.diff?.addedOrChanged = Array(cut.kept.dropFirst(removedKept))
            result.nodes = result.diff?.addedOrChanged ?? []
            result.omittedNodes = cut.omitted
        } else {
            let cut = ForestCut(roots: snapshot.nodes.map { ($0, Character("-")) }).cut(toBytes: maxBytes - headerBytes)
            result.nodes = cut.kept
            result.omittedNodes = cut.omitted
        }
        result.omittedHint = result.omittedNodes.map { _ in SnapshotRenderer.tokenHint }
        return result
    }

    static func weight(of node: SnapshotNode) -> Int {
        1 + (node.omittedChildren ?? 0) + countSubtree(node.children)
    }

    static func scopeHint(for node: SnapshotNode, otherwise fallback: String) -> String {
        node.ref.map { "use --scope \($0)" } ?? fallback
    }

    private static func limited(_ nodes: [SnapshotNode], depth: Int, maxDepth: Int) -> [SnapshotNode] {
        nodes.map { node in
            var node = node
            if depth >= maxDepth {
                if !node.children.isEmpty {
                    node.omittedChildren = (node.omittedChildren ?? 0) + countSubtree(node.children)
                    node.children = []
                }
            } else {
                node.children = limited(node.children, depth: depth + 1, maxDepth: maxDepth)
            }
            return node
        }
    }

    /// Whole lines of `text` that fit in `available` bytes, or the start of the first line when none fits.
    private static func trimmedLines(_ text: String, toBytes available: Int) -> String {
        guard available > 0 else { return "" }
        var kept = ""
        var used = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineBytes = line.utf8.count + 1
            if used + lineBytes <= available {
                kept += line + "\n"
                used += lineBytes
                continue
            }
            guard kept.isEmpty else { break }
            for character in line {
                let size = character.utf8.count
                guard used + size + 1 <= available else { break }
                kept.append(character)
                used += size
            }
            return kept.isEmpty ? "" : kept + "\n"
        }
        return kept
    }
}

/// A forest flattened in document order, as it is rendered. Keeping the first `k` entries always gives a
/// valid tree, because every node comes after its parent.
private struct ForestCut {
    struct Entry {
        var depth: Int
        var parent: Int?
        /// One past the last entry of this node's subtree.
        var end: Int
        /// Bytes of the node's own line, and of its own omission line if a depth cut left one.
        var bytes: Int
        var omissionHint: String
    }

    struct Result {
        var kept: [SnapshotNode]
        var omitted: Int?
    }

    private let roots: [(node: SnapshotNode, bullet: Character)]
    private var entries: [Entry] = []
    /// `weights[i]` is the number of nodes the first `i` entries stand for, depth-cut nodes included.
    private var weights: [Int] = [0]

    init(roots: [(SnapshotNode, Character)]) {
        self.roots = roots.map { (node: $0.0, bullet: $0.1) }
        for root in self.roots {
            flatten(root.node, depth: 0, parent: nil, bullet: root.bullet)
        }
    }

    private mutating func flatten(_ node: SnapshotNode, depth: Int, parent: Int?, bullet: Character) {
        let index = entries.count
        var bytes = SnapshotRenderer.line(for: node, depth: depth, bullet: bullet).utf8.count
        if let omitted = node.omittedChildren, omitted > 0, node.children.isEmpty {
            let hint = node.omittedHint ?? SnapshotRenderer.depthHint
            bytes += SnapshotRenderer.omissionLine(count: omitted, hint: hint, depth: depth + 1).utf8.count
        }
        let hint = SnapshotBudgeter.scopeHint(for: node, otherwise: SnapshotRenderer.tokenHint)
        entries.append(Entry(depth: depth, parent: parent, end: index + 1, bytes: bytes, omissionHint: hint))
        weights.append(weights[index] + 1 + (node.omittedChildren ?? 0))
        for child in node.children {
            flatten(child, depth: depth + 1, parent: index, bullet: bullet)
        }
        entries[index].end = entries.count
    }

    /// Keeps the most entries, in order, whose lines and omission lines fit in `available` bytes.
    func cut(toBytes available: Int) -> Result {
        var keep = 0
        var used = 0
        for candidate in 1..<max(entries.count, 1) {
            used += entries[candidate - 1].bytes
            guard used <= available else { break }
            if used + omissionBytes(keeping: candidate) <= available {
                keep = candidate
            }
        }
        var index = 0
        var omittedRoots = 0
        var kept: [SnapshotNode] = []
        for root in roots {
            if index >= keep {
                omittedRoots += SnapshotBudgeter.weight(of: root.node)
                index = entries[index].end
            } else if let node = cutNode(root.node, index: &index, keep: keep) {
                kept.append(node)
            }
        }
        return Result(kept: kept, omitted: omittedRoots > 0 ? omittedRoots : nil)
    }

    /// Bytes of the omission lines needed when only the first `keep` entries are kept.
    private func omissionBytes(keeping keep: Int) -> Int {
        var bytes = 0
        var boundary = weights[keep]
        var ancestor = entries[keep].parent
        while let current = ancestor {
            let count = weights[entries[current].end] - boundary
            if count > 0 {
                let entry = entries[current]
                bytes += SnapshotRenderer.omissionLine(count: count, hint: entry.omissionHint, depth: entry.depth + 1)
                    .utf8.count
            }
            boundary = weights[entries[current].end]
            ancestor = entries[current].parent
        }
        let rootCount = weights[entries.count] - boundary
        if rootCount > 0 {
            bytes += SnapshotRenderer.omissionLine(count: rootCount, hint: SnapshotRenderer.tokenHint, depth: 0)
                .utf8.count
        }
        return bytes
    }

    private func cutNode(_ node: SnapshotNode, index: inout Int, keep: Int) -> SnapshotNode? {
        guard index < keep else {
            index = entries[index].end
            return nil
        }
        let entry = entries[index]
        index += 1
        var result = node
        result.children = []
        var omitted = 0
        for child in node.children {
            if index >= keep {
                omitted += SnapshotBudgeter.weight(of: child)
                index = entries[index].end
            } else if let kept = cutNode(child, index: &index, keep: keep) {
                result.children.append(kept)
            }
        }
        if omitted > 0 {
            result.omittedChildren = (result.omittedChildren ?? 0) + omitted
            result.omittedHint = entry.omissionHint
        }
        return result
    }
}
