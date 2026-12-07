/// Computes sizes and positions in whole cells and keeps what it computed between passes.
///
/// Two things make a pass after a small change cheap:
///
/// - **Per-node cache.** The result of laying out a node under a proposal is kept by node identity. A
///   node whose subtree did not change answers from the cache.
/// - **Relayout boundaries.** When only a child of a container changed, the child is laid out again under
///   each proposal the container offered it before. If every size comes out as before, the container's
///   own result still holds and its other children are not visited at all.
struct LayoutEngine: Sendable {
    private struct CachedLayout: Sendable {
        var proposal: ProposedCellSize
        var box: LayoutBox
    }

    /// Results kept per node. A node is rarely offered more proposals than this in one pass.
    private static let entriesPerNode = 4

    var texts = TextLayoutCache()
    /// Scroll offsets and list windows. Layout is the only writer.
    var scroll = ScrollStore()
    /// Nodes whose layout was computed, not reused, since the last `resetCounters()`.
    private(set) var visits = 0

    private var cache: [Int: [CachedLayout]] = [:]
    /// Observations of the containers being laid out, innermost last.
    private var frames: [[Observation]] = []

    mutating func resetCounters() {
        visits = 0
        texts.resetCounters()
    }

    /// Forgets nodes that left the view tree.
    mutating func retire(_ serials: [Int]) {
        for serial in serials {
            cache[serial] = nil
            scroll.retire(serial)
        }
    }

    mutating func layout(_ node: ViewNode, _ proposal: ProposedCellSize) -> LayoutBox {
        if let cached = cache[node.serial]?.first(where: { $0.proposal == proposal })?.box {
            if cached.stamp == node.stamp, isCurrent(cached, for: node) { return cached }
            if cached.coreStamp == node.coreStamp, var patched = patch(cached, for: node) {
                patched.epoch = scroll.epoch
                store(patched, for: proposal)
                return patched
            }
        }
        visits += 1
        frames.append([])
        var box = node.spec.layout(node, proposal, &self)
        box.observations = frames.removeLast()
        box.epoch = scroll.epoch
        store(box, for: proposal)
        return box
    }

    /// Lays out a child of the container being computed and records what the container saw.
    mutating func measure(_ child: ViewNode, _ proposal: ProposedCellSize) -> LayoutBox {
        let box = layout(child, proposal)
        observe(child, .size(proposal, box.size))
        return box
    }

    mutating func minimumCols(of child: ViewNode) -> Int {
        let minimum = child.spec.minimumCols(child, &self)
        observe(child, .minimum(minimum))
        return minimum
    }

    mutating func flex(of child: ViewNode, along axis: Axis) -> FlexTraits {
        let traits = Self.flexTraits(of: child, along: axis)
        observe(child, .flex(axis, traits))
        return traits
    }

    /// Lays out the content of a wrapper node: one child takes the proposal as it is, several children
    /// are stacked along `axis`.
    mutating func content(
        of node: ViewNode, _ proposal: ProposedCellSize, axis: Axis = .vertical
    ) -> StackFlow.Result {
        guard node.children.count == 1, let child = node.children.first else {
            return StackFlow(axis: axis).arrange(node.children, proposal, &self)
        }
        let box = measure(child, proposal)
        return StackFlow.Result(size: box.size, placed: [PlacedBox(origin: .zero, proposal: proposal, box: box)])
    }

    /// Grow weight and priority of a node. Transparent wrappers pass on the values of their child.
    static func flexTraits(of node: ViewNode, along axis: Axis) -> FlexTraits {
        var inherited = FlexTraits(grow: node.spec.intrinsicGrow(along: axis), priority: 0)
        if node.spec.isTransparent, node.children.count == 1, let child = node.children.first {
            let passed = flexTraits(of: child, along: axis)
            inherited = FlexTraits(grow: max(inherited.grow, passed.grow), priority: passed.priority)
        }
        return FlexTraits(
            grow: node.traits.grow ?? inherited.grow,
            priority: node.traits.priority ?? inherited.priority
        )
    }

    /// A box without scrolling content does not depend on scroll state. One with scrolling content is
    /// stale once any scroll state changed after it was computed.
    private func isCurrent(_ box: LayoutBox, for node: ViewNode) -> Bool {
        !node.isStateful || box.epoch == scroll.epoch
    }

    private mutating func observe(_ child: ViewNode, _ probe: Observation.Probe) {
        guard !frames.isEmpty else { return }
        frames[frames.count - 1].append(Observation(serial: child.serial, probe: probe))
    }

    private mutating func store(_ box: LayoutBox, for proposal: ProposedCellSize) {
        var entries = cache[box.serial] ?? []
        if let index = entries.firstIndex(where: { $0.proposal == proposal }) {
            entries[index].box = box
        } else {
            if entries.count >= Self.entriesPerNode { entries.removeFirst() }
            entries.append(CachedLayout(proposal: proposal, box: box))
        }
        cache[box.serial] = entries
    }

    /// Reuses `old` for a node whose own values are unchanged but whose children changed. Returns nil
    /// when a changed child no longer answers the container's observations as before.
    private mutating func patch(_ old: LayoutBox, for node: ViewNode) -> LayoutBox? {
        guard old.isPatchable, old.children.count == node.children.count else { return nil }
        var box = old
        for (index, child) in node.children.enumerated() {
            let placed = old.children[index]
            guard placed.box.serial == child.serial else { return nil }
            if placed.box.stamp == child.stamp, isCurrent(placed.box, for: child) { continue }
            guard stillHolds(old.observations, for: child) else { return nil }
            box.children[index].box = layout(child, placed.proposal)
        }
        box.stamp = node.stamp
        return box
    }

    private mutating func stillHolds(_ observations: [Observation], for child: ViewNode) -> Bool {
        for observation in observations where observation.serial == child.serial {
            switch observation.probe {
            case let .size(proposal, size):
                if layout(child, proposal).size != size { return false }
            case .minimum(let minimum):
                if child.spec.minimumCols(child, &self) != minimum { return false }
            case let .flex(axis, traits):
                if Self.flexTraits(of: child, along: axis) != traits { return false }
            }
        }
        return true
    }
}
