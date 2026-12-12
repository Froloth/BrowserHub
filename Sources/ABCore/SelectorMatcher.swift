/// Matches `text=` and `role=` targets against a cleaned-up snapshot tree.
///
/// Callers pass a tree normalized in full mode with names left whole, so every node and every text run
/// can match. Only nodes with a DOM identity (`key`) are returned, because only those can be acted on.
public enum SelectorMatcher {
    /// The matching nodes in document order. `elementRef` and `css` targets match nothing here.
    public static func matchingNodes(for target: ActionTarget, in nodes: [SnapshotNode]) -> [SnapshotNode] {
        switch target {
        case .role(let selector):
            var result: [SnapshotNode] = []
            collectRoleMatches(selector, in: nodes, into: &result)
            return result
        case .text(let selector):
            return innermostTextMatches(selector, in: nodes)
        case .elementRef, .css:
            return []
        }
    }

    private static func collectRoleMatches(
        _ selector: RoleSelector,
        in nodes: [SnapshotNode],
        into result: inout [SnapshotNode]
    ) {
        for node in nodes {
            if node.key != nil, node.role == selector.role, selector.level == nil || node.level == selector.level,
                selector.name.map({ nameMatches(node.name, query: $0, exact: selector.exact) }) ?? true {
                result.append(node)
            }
            collectRoleMatches(selector, in: node.children, into: &result)
        }
    }

    /// A node is returned only when none of its descendants is, so a container and the element inside it
    /// that carries the text are never both returned.
    private static func innermostTextMatches(_ selector: TextSelector, in nodes: [SnapshotNode]) -> [SnapshotNode] {
        var result: [SnapshotNode] = []
        for node in nodes {
            let inner = innermostTextMatches(selector, in: node.children)
            if !inner.isEmpty {
                result += inner
            } else if node.key != nil, nameMatches(node.name, query: selector.query, exact: selector.exact) {
                result.append(node)
            }
        }
        return result
    }

    private static func nameMatches(_ name: String, query: String, exact: Bool) -> Bool {
        exact ? name == query : name.lowercased().contains(query.lowercased())
    }
}
