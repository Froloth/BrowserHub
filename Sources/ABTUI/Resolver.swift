/// Values that flow from a view down to the views it contains while the tree is evaluated.
struct ResolveContext: Sendable {
    /// The resolved style a text node inherits.
    var style = TUIStyle.plain
    /// Axis of the nearest enclosing stack. `Spacer` and `Divider` orient themselves by it.
    var axis = Axis.vertical
    /// Traits set by modifiers, waiting for the next node that is created.
    var pending = NodeTraits()
    var isDisabled = false
    var position = NodePosition.seed
    /// The nodes this level produced in the previous evaluation, for keeping identities.
    var previous: PreviousChildren?
    /// Anchor of the enclosing `ScrollView`, for a `List` that is its content.
    var scrollAnchor: ScrollAnchor?

    func child(_ component: UInt64) -> Self {
        var copy = self
        copy.position = NodePosition.mix(position, component)
        return copy
    }
}

struct PreviousChildren: Sendable {
    let nodes: [ViewNode]
    private let indexByPosition: [UInt64: Int]

    init(_ nodes: [ViewNode]) {
        self.nodes = nodes
        var index: [UInt64: Int] = [:]
        index.reserveCapacity(nodes.count)
        for (offset, node) in nodes.enumerated() {
            index[node.position] = offset
        }
        indexByPosition = index
    }

    func match(_ position: UInt64) -> ViewNode? {
        indexByPosition[position].map { nodes[$0] }
    }
}

/// Turns views into `ViewNode` trees and re-evaluates only the scopes whose slots changed.
struct Resolver {
    let store: SlotStore
    /// Slots changed since the tree was last brought up to date.
    var dirty = SlotMask()
    /// Stateful nodes that must be laid out again although no slot they read changed.
    var forced: Set<Int> = []
    /// What the last layout of each lazy list wants realized, by node identity.
    var hints: [Int: ListWindowHint] = [:]
    /// Stamp given to everything this pass changes.
    var passStamp: UInt64
    var nextSerial: Int
    /// Serials of nodes that left the tree in this pass.
    var retired: [Int] = []
    /// View bodies and scopes evaluated in this pass.
    var evaluated = 0

    mutating func resolve<View: TUIView>(_ view: View, _ context: ResolveContext) -> [ViewNode] {
        if let primitive = view as? any PrimitiveView {
            return primitive.resolve(&self, context)
        }
        evaluated += 1
        return resolve(view.body, context)
    }

    /// Makes the node for `spec` and resolves its children with a fresh child context.
    mutating func node(
        _ spec: any NodeSpec,
        _ context: ResolveContext,
        children build: (inout Self, ResolveContext) -> [ViewNode]
    ) -> ViewNode {
        let old = context.previous?.match(context.position)
        var childContext = context
        childContext.pending = NodeTraits()
        childContext.position = NodePosition.seed
        childContext.previous = old.map { PreviousChildren($0.children) }
        childContext.axis = spec.childAxis ?? context.axis
        let children = build(&self, childContext)
        return assemble(spec, context, old: old, children: children)
    }

    mutating func leaf(
        _ spec: any NodeSpec, _ context: ResolveContext, interaction: NodeInteraction? = nil
    ) -> ViewNode {
        var node = assemble(spec, context, old: context.previous?.match(context.position), children: [])
        node.interaction = interaction
        return node
    }

    /// Evaluates a slot-reading view and remembers it for selective re-evaluation.
    mutating func scoped(_ view: any ScopedView, _ context: ResolveContext) -> ViewNode {
        evaluated += 1
        let resolved = view.resolveScope(&self, context)
        var node = resolved.node
        var stored = context
        stored.previous = nil
        node.scope = ScopeRecord(view: view, context: stored, mask: resolved.mask)
        node.dependencies.formUnion(resolved.mask)
        return node
    }

    /// Brings `node` up to date. Returns true when the subtree changed.
    mutating func update(_ node: inout ViewNode) -> Bool {
        let touched = node.isStateful && !forced.isEmpty
        guard touched || node.dependencies.intersects(dirty) else { return false }
        let isForced = forced.contains(node.serial)
        if let scope = node.scope, isForced || scope.mask.intersects(dirty) {
            let before = node.stamp
            var context = scope.context
            context.previous = PreviousChildren([node])
            node = scoped(scope.view, context)
            if isForced { node.stamp = passStamp }
            return node.stamp != before
        }
        var changed = isForced
        for index in node.children.indices where update(&node.children[index]) {
            changed = true
        }
        if changed {
            node.stamp = passStamp
            summarize(&node)
        }
        return changed
    }

    private mutating func assemble(
        _ spec: any NodeSpec, _ context: ResolveContext, old: ViewNode?, children: [ViewNode]
    ) -> ViewNode {
        var traits = context.pending
        traits.isDisabled = context.isDisabled
        var kept = children
        if old != nil { makeSerialsUnique(&kept) }
        var node = ViewNode(
            spec: spec, traits: traits, style: context.style, children: kept,
            serial: old?.serial ?? takeSerial(), position: context.position,
            stamp: passStamp, coreStamp: passStamp
        )
        summarize(&node)
        guard let old else { return node }
        retireDropped(old.children, kept: kept)
        let sameSerials = old.children.count == kept.count
            && zip(old.children, kept).allSatisfy { $0.serial == $1.serial }
        let sameCore = sameSerials && old.traits == traits && old.style == context.style
            && old.spec.isEqual(to: spec)
        if sameCore {
            node.coreStamp = old.coreStamp
            if zip(old.children, kept).allSatisfy({ $0.stamp == $1.stamp }) {
                node.stamp = old.stamp
            }
        }
        return node
    }

    /// Recomputes the values a node derives from its children.
    private func summarize(_ node: inout ViewNode) {
        var mask = node.scope?.mask ?? SlotMask()
        var stateful = node.spec is any StatefulNodeSpec
        for child in node.children {
            mask.formUnion(child.dependencies)
            stateful = stateful || child.isStateful
        }
        node.dependencies = mask
        node.isStateful = stateful
    }

    private mutating func takeSerial() -> Int {
        defer { nextSerial += 1 }
        return nextSerial
    }

    /// Two views with the same identity under one parent would share a serial. The later one gets new
    /// serials, so the caches never mix them up.
    private mutating func makeSerialsUnique(_ nodes: inout [ViewNode]) {
        var seen: Set<Int> = []
        for index in nodes.indices where !seen.insert(nodes[index].serial).inserted {
            renumber(&nodes[index])
        }
    }

    private mutating func renumber(_ node: inout ViewNode) {
        node.serial = takeSerial()
        node.stamp = passStamp
        node.coreStamp = passStamp
        for index in node.children.indices {
            renumber(&node.children[index])
        }
    }

    private mutating func retireDropped(_ old: [ViewNode], kept: [ViewNode]) {
        if old.count == kept.count, zip(old, kept).allSatisfy({ $0.serial == $1.serial }) { return }
        let alive = Set(kept.map(\.serial))
        for node in old where !alive.contains(node.serial) {
            retire(node)
        }
    }

    private mutating func retire(_ node: ViewNode) {
        retired.append(node.serial)
        for child in node.children {
            retire(child)
        }
    }
}

/// Marks node kinds whose layout keeps state between passes, such as a scroll offset.
protocol StatefulNodeSpec: NodeSpec {}
