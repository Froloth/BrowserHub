/// Compares a snapshot with the previous snapshot of the same mode for `snapshot --diff`.
public enum SnapshotDiffer {
    /// Roles whose nodes have no ref but whose appearance or change matters to the caller.
    static let contentRoles: Set<String> = [AXRole.heading, "alert", "alertdialog", AXRole.text, "status"]

    /// Returns `current` with `diff` set and `nodes` holding the new or changed nodes.
    ///
    /// Without a previous snapshot of the same generation everything counts as new and `nodes` is the whole
    /// tree. Otherwise ref-bearing nodes are compared by ref (role, name, value, level and states), and
    /// headings, messages and text are compared by content. Entries in the diff carry no children.
    public static func diff(previous: Snapshot?, current: Snapshot) -> Snapshot {
        var result = current
        guard let previous, previous.generation == current.generation else {
            result.diff = SnapshotDiff(changed: true, addedOrChanged: current.nodes, removed: [])
            return result
        }
        let before = entries(of: previous.nodes)
        let after = entries(of: current.nodes)
        let addedOrChanged = changes(from: before, to: after)
        // A changed node is listed twice: its old form as removed and its new form as changed.
        let removed = changes(from: after, to: before)
        let changed = !addedOrChanged.isEmpty || !removed.isEmpty
        result.nodes = addedOrChanged
        result.diff = SnapshotDiff(changed: changed, addedOrChanged: addedOrChanged, removed: removed)
        return result
    }

    /// `previous` with the changes of `diff` made: removed entries taken out, new or changed entries put in.
    ///
    /// The result is flat: it holds only the entries a diff compares. Used to move a baseline by exactly
    /// what a cut diff delivered, so that the next diff reports the rest.
    public static func applying(_ diff: SnapshotDiff, to previous: Snapshot) -> Snapshot {
        var result = entries(of: previous.nodes)
        for node in diff.removed {
            let gone = signature(of: node)
            if let index = result.firstIndex(where: { $0.ref == node.ref && signature(of: $0) == gone }) {
                result.remove(at: index)
            }
        }
        for node in entries(of: diff.addedOrChanged) {
            if let ref = node.ref, let index = result.firstIndex(where: { $0.ref == ref }) {
                result[index] = node
            } else {
                result.append(node)
            }
        }
        var snapshot = previous
        snapshot.nodes = result
        return snapshot
    }

    /// Entries of `after` that `before` does not have: a ref that is new or whose node differs, or content
    /// that `before` has fewer times.
    private static func changes(from before: [SnapshotNode], to after: [SnapshotNode]) -> [SnapshotNode] {
        let beforeByRef = Dictionary(before.compactMap { node in node.ref.map { ($0, node) } }) { first, _ in first }
        var unmatched = signatureCounts(before.filter { $0.ref == nil })
        var result: [SnapshotNode] = []
        for node in after {
            if let ref = node.ref {
                if beforeByRef[ref].map(signature) != signature(of: node) {
                    result.append(node)
                }
            } else if let count = unmatched[signature(of: node)], count > 0 {
                unmatched[signature(of: node)] = count - 1
            } else {
                result.append(node)
            }
        }
        return result
    }

    /// Ref-bearing and content nodes in document order, without their children.
    private static func entries(of nodes: [SnapshotNode]) -> [SnapshotNode] {
        var result: [SnapshotNode] = []
        for node in nodes {
            if node.ref != nil || contentRoles.contains(node.role) {
                var entry = node
                entry.children = []
                entry.omittedChildren = nil
                entry.omittedHint = nil
                result.append(entry)
            }
            result += entries(of: node.children)
        }
        return result
    }

    private struct Signature: Hashable {
        var role: String
        var name: String
        var value: String?
        var level: Int?
        var states: [String]
    }

    private static func signature(of node: SnapshotNode) -> Signature {
        Signature(role: node.role, name: node.name, value: node.value, level: node.level, states: node.states)
    }

    private static func signatureCounts(_ nodes: [SnapshotNode]) -> [Signature: Int] {
        nodes.reduce(into: [:]) { counts, node in counts[signature(of: node), default: 0] += 1 }
    }
}
