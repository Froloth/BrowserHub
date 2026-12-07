struct StackSpec: NodeSpec, Equatable {
    var axis: Axis
    var horizontal: HorizontalAlignment
    var vertical: VerticalAlignment
    var spacing: Int

    var label: String { axis == .horizontal ? "hstack" : "vstack" }
    var childAxis: Axis? { axis }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let flow = StackFlow(axis: axis, spacing: spacing, horizontal: horizontal, vertical: vertical)
        let result = flow.arrange(node.children, proposal, &engine)
        var box = LayoutBox(node, size: result.size)
        box.children = result.placed
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        StackFlow(axis: axis, spacing: spacing).minimumCols(node.children, &engine)
    }
}

/// A node that adds nothing of its own: the root of a screen and the node of a `SlotScope`.
struct PassthroughSpec: NodeSpec, Equatable {
    var name: String
    var axis: Axis

    var label: String { name }
    var isTransparent: Bool { true }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        let result = engine.content(of: node, proposal, axis: axis)
        var box = LayoutBox(node, size: result.size)
        box.children = result.placed
        return box
    }

    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        StackFlow(axis: axis).minimumCols(node.children, &engine)
    }
}

/// The stack algorithm: children along one axis, each as long as it asks to be, then squeezed or
/// stretched to the offered length.
struct StackFlow {
    struct Result {
        var size: CellSize
        var placed: [PlacedBox]
    }

    var axis: Axis
    var spacing = 0
    var horizontal = HorizontalAlignment.leading
    var vertical = VerticalAlignment.top

    func arrange(
        _ children: [ViewNode], _ proposal: ProposedCellSize, _ engine: inout LayoutEngine
    ) -> Result {
        guard !children.isEmpty else { return Result(size: .zero, placed: []) }
        let flex = children.map { engine.flex(of: $0, along: axis) }
        let cross = proposal.cross(axis)
        let probe = ProposedCellSize(main: nil, cross: cross, axis: axis)
        var proposals = Array(repeating: probe, count: children.count)
        var boxes = children.map { engine.measure($0, probe) }
        var lengths = boxes.map { $0.size.main(axis) }
        if let main = proposal.main(axis) {
            let available = max(0, main - spacing * (children.count - 1))
            lengths = fit(lengths, to: available, children, flex, &engine)
        }
        for index in children.indices where lengths[index] != boxes[index].size.main(axis) {
            proposals[index] = ProposedCellSize(main: lengths[index], cross: cross, axis: axis)
            boxes[index] = engine.measure(children[index], proposals[index])
        }
        if cross == nil {
            stretch(children, &boxes, &proposals, &engine)
        }
        return place(boxes, proposals, lengths: lengths, grows: flex.map { $0.grow > 0 })
    }

    /// The narrowest the children can get side by side, or the widest minimum when they are stacked.
    func minimumCols(_ children: [ViewNode], _ engine: inout LayoutEngine) -> Int {
        let minimums = children.map { $0.spec.minimumCols($0, &engine) }
        if axis == .vertical {
            return minimums.max() ?? 0
        }
        return minimums.reduce(0, +) + spacing * max(0, children.count - 1)
    }

    /// With no length offered across the stack, the stack is as thick as its thickest child. Thinner
    /// children are offered that thickness, so a divider or a text field reaches from edge to edge.
    private func stretch(
        _ children: [ViewNode], _ boxes: inout [LayoutBox], _ proposals: inout [ProposedCellSize],
        _ engine: inout LayoutEngine
    ) {
        let cross = boxes.reduce(0) { max($0, $1.size.cross(axis)) }
        for index in children.indices where boxes[index].size.cross(axis) < cross {
            proposals[index] = ProposedCellSize(main: proposals[index].main(axis), cross: cross, axis: axis)
            boxes[index] = engine.measure(children[index], proposals[index])
        }
    }

    private func fit(
        _ lengths: [Int], to available: Int, _ children: [ViewNode], _ flex: [FlexTraits],
        _ engine: inout LayoutEngine
    ) -> [Int] {
        let total = lengths.reduce(0, +)
        if total < available {
            return Self.grow(lengths, weights: flex.map(\.grow), extra: available - total)
        }
        guard total > available else { return lengths }
        // Only columns can be squeezed: a text that gets fewer columns wraps, but nothing gets shorter.
        let minimums = axis == .horizontal ? children.map { engine.minimumCols(of: $0) } : lengths
        let demands = zip(lengths, minimums).map { ShrinkDemand(length: $0, minimum: min($0, $1)) }
        return Self.shrink(demands, priorities: flex.map(\.priority), deficit: total - available)
    }

    private func place(
        _ boxes: [LayoutBox], _ proposals: [ProposedCellSize], lengths: [Int], grows: [Bool]
    ) -> Result {
        let cross = boxes.reduce(0) { max($0, $1.size.cross(axis)) }
        var placed: [PlacedBox] = []
        placed.reserveCapacity(boxes.count)
        var offset = 0
        for (index, box) in boxes.enumerated() {
            let size = box.size
            let across = axis == .horizontal
                ? vertical.offset(of: size.rows, in: cross)
                : horizontal.offset(of: size.cols, in: cross)
            let origin = CellPoint(main: offset, cross: across, axis: axis)
            placed.append(PlacedBox(origin: origin, proposal: proposals[index], box: box))
            // A child that was given extra space owns it even when it draws less.
            let length = grows[index] ? max(lengths[index], size.main(axis)) : size.main(axis)
            offset += length + spacing
        }
        let main = max(0, offset - spacing)
        return Result(size: CellSize(main: main, cross: cross, axis: axis), placed: placed)
    }
}

struct ShrinkDemand: Equatable {
    var length: Int
    var minimum: Int
}

extension StackFlow {
    /// Hands `extra` cells to the children with a grow weight, in proportion to the weights.
    static func grow(_ lengths: [Int], weights: [Int], extra: Int) -> [Int] {
        let totalWeight = weights.reduce(0, +)
        guard totalWeight > 0, extra > 0 else { return lengths }
        var result = lengths
        var handed = 0
        for index in lengths.indices where weights[index] > 0 {
            let share = extra * weights[index] / totalWeight
            result[index] += share
            handed += share
        }
        // Whole cells left over by the division go to the first growing children, one each.
        for index in lengths.indices where weights[index] > 0 && handed < extra {
            result[index] += 1
            handed += 1
        }
        return result
    }

    /// Removes `deficit` cells. Children with the lowest priority give up space first; children of equal
    /// priority are levelled from the longest down, so short ones keep their length as long as possible.
    ///
    /// One sort by priority and length, then one walk over the sorted children: `O(n log n)`.
    static func shrink(_ demands: [ShrinkDemand], priorities: [Int], deficit: Int) -> [Int] {
        var result = demands.map(\.length)
        var remaining = deficit
        let order = demands.indices.sorted { lhs, rhs in
            if priorities[lhs] != priorities[rhs] { return priorities[lhs] < priorities[rhs] }
            if demands[lhs].length != demands[rhs].length { return demands[lhs].length > demands[rhs].length }
            return lhs < rhs
        }
        var start = 0
        while start < order.count, remaining > 0 {
            var end = start
            while end < order.count, priorities[order[end]] == priorities[order[start]] {
                end += 1
            }
            remaining -= level(Array(order[start..<end]), demands, remove: remaining, into: &result)
            start = end
        }
        return result
    }

    /// Shortens one priority group by up to `amount` cells and returns how many cells it removed.
    /// `group` is sorted from the longest child to the shortest.
    private static func level(
        _ group: [Int], _ demands: [ShrinkDemand], remove amount: Int, into result: inout [Int]
    ) -> Int {
        let capacity = group.reduce(0) { $0 + demands[$1].length - demands[$1].minimum }
        if capacity <= amount {
            for index in group {
                result[index] = demands[index].minimum
            }
            return capacity
        }
        // Find how many of the longest children must come down to one common length.
        var sum = 0
        var cut = 0
        var levelLength = 0
        for (position, index) in group.enumerated() {
            sum += demands[index].length
            cut = position + 1
            levelLength = max(0, sum - amount) / cut
            let next = position + 1 < group.count ? demands[group[position + 1]].length : 0
            if levelLength >= next { break }
        }
        let spare = max(0, sum - amount) - levelLength * cut
        var removed = 0
        for (position, index) in group.prefix(cut).enumerated() {
            let target = max(demands[index].minimum, levelLength + (position < spare ? 1 : 0))
            removed += demands[index].length - target
            result[index] = target
        }
        return removed
    }
}
