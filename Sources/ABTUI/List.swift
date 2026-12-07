/// A scrolling column of rows, one per item, that keeps views only for the rows near its viewport.
///
/// - Rows are identified by the item's id. Ids must be unique within the list.
/// - A row whose item is equal to the item it showed before is not evaluated again, so `row` should
///   depend on nothing but the item and on slots it reads in a `SlotScope` of its own.
/// - Rows within `LazyListMetrics.lazyMargin` viewports of the viewport have views; they are released
///   once they are further away than `LazyListMetrics.lazyKeep` viewports.
/// - When rows are inserted, removed, resized or moved, the topmost visible row that kept its place in
///   the order stays on the same screen row.
///
/// The list takes the space it is offered. `anchor` defaults to the anchor of an enclosing `ScrollView`,
/// or `.top`.
public struct List<Item: Sendable & Equatable, RowContent: TUIView>: TUIView, PrimitiveView, ScopedView {
    public typealias Body = Never

    let items: [Item]
    let keys: [ItemKey]
    let anchor: ScrollAnchor?
    let row: @Sendable (Item) -> RowContent

    public init<Data: Sequence, ID: Hashable & Sendable>(
        _ data: Data,
        id: KeyPath<Item, ID>,
        anchor: ScrollAnchor? = nil,
        @TUIBuilder row: @escaping @Sendable (Item) -> RowContent
    ) where Data.Element == Item {
        items = Array(data)
        keys = items.map { ItemKey($0[keyPath: id]) }
        self.anchor = anchor
        self.row = row
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.scoped(self, context)]
    }

    func resolveScope(
        _ resolver: inout Resolver, _ context: ResolveContext
    ) -> (node: ViewNode, mask: SlotMask) {
        let old = context.previous?.match(context.position)
        let oldSpec = old?.spec as? ListSpec
        let oldItems = (old?.scope?.view as? Self)?.items ?? []
        let diff = oldSpec.map { ListDiff(old: $0.keys, new: keys) } ?? .identity(count: keys.count)
        var previous: PreviousList?
        if let old, let oldSpec {
            previous = PreviousList(
                keys: oldSpec.keys, realized: oldSpec.realized, revision: oldSpec.revision,
                hint: resolver.hints[old.serial]
            )
        }
        let scrollAnchor = anchor ?? context.scrollAnchor ?? .top
        let range = ListReconciler.plan(count: keys.count, anchor: scrollAnchor, previous: previous, diff: diff)
        let spec = ListSpec(keys: keys, realized: range, anchor: scrollAnchor, following: oldSpec, by: diff)
        var rows = context
        rows.scrollAnchor = nil
        let node = resolver.node(spec, rows) { resolver, context in
            range.map { index in
                let reusable = diff.oldIndex(ofNew: index, key: keys[index])
                    .flatMap { oldItems.indices.contains($0) ? oldItems[$0] : nil }
                return resolveRow(index, unchangedFrom: reusable, &resolver, context)
            }
        }
        return (node, SlotMask())
    }

    /// The node of one row. A row that showed an equal item keeps its node; only slot scopes inside it
    /// that read a changed slot are evaluated again.
    private func resolveRow(
        _ index: Int, unchangedFrom oldItem: Item?, _ resolver: inout Resolver, _ context: ResolveContext
    ) -> ViewNode {
        let rowContext = context.child(keys[index].stableHash)
        if oldItem == items[index], var kept = context.previous?.match(rowContext.position) {
            _ = resolver.update(&kept)
            return kept
        }
        let item = items[index]
        return resolver.node(PassthroughSpec(name: "row", axis: .vertical), rowContext) { resolver, context in
            resolver.resolve(row(item), context)
        }
    }
}

/// The node of a `List`: the keys of all rows and the range of rows that have views.
struct ListSpec: LazyListSpec {
    var keys: [ItemKey]
    /// Indices of the rows that are children of the node, in order.
    var realized: Range<Int>
    var anchor: ScrollAnchor
    /// Counts the changes of `keys`.
    var revision: UInt64 = 1
    /// `diff` leads from the keys the list had at this revision to `keys`.
    var baseRevision: UInt64 = 0
    var diff: ListDiff

    init(keys: [ItemKey], realized: Range<Int>, anchor: ScrollAnchor, following old: Self?, by diff: ListDiff) {
        self.keys = keys
        self.realized = realized
        self.anchor = anchor
        self.diff = diff
        guard let old else { return }
        if diff.isIdentity {
            revision = old.revision
            baseRevision = old.baseRevision
            self.diff = old.diff
        } else {
            revision = old.revision + 1
            baseRevision = old.revision
        }
    }

    var label: String {
        "list anchor=\(anchor) rows=\(keys.count) realized=\(realized.lowerBound)..<\(realized.upperBound)"
    }

    func intrinsicGrow(along _: Axis) -> Int { 1 }

    func minimumCols(_: ViewNode, _: inout LayoutEngine) -> Int { 0 }

    /// Keys are compared by revision: two specs of one node with the same revision hold the same keys.
    func isEqual(to other: any NodeSpec) -> Bool {
        guard let list = other as? Self else { return false }
        return revision == list.revision && realized == list.realized && anchor == list.anchor
    }

    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox {
        var box = LayoutBox(node, size: CellSize(cols: proposal.cols ?? 0, rows: proposal.rows ?? 0))
        box.isPatchable = false
        // Without a size there is no viewport yet. The container that asked comes back with one.
        guard let cols = proposal.cols, let viewport = proposal.rows else { return box }
        let rowProposal = ProposedCellSize(cols: cols, rows: nil)
        let rows = node.children.map { engine.layout($0, rowProposal) }
        let frame = ListFrame(spec: self, heights: rows.map(\.size.rows), viewport: viewport)
        var state = engine.scroll.states[node.serial] ?? ScrollState(isPinned: anchor == .bottom)
        let held = ListAnchor.choose(carried(from: state))
        let settled = ScrollSettling(
            offset: held.map { frame.top(of: $0.index) - $0.row } ?? state.offset,
            isPinned: state.isPinned, anchor: anchor, motions: engine.scroll.takeMotions(for: node.serial)
        )
        .settle(content: frame.contentRows, viewport: viewport)
        state.offset = settled.offset
        state.isPinned = settled.isPinned
        state.wasClamped = settled.wasClamped
        state.anchor = settled.isPinned ? nil : held?.key
        state.contentRows = frame.contentRows
        state.viewportRows = viewport
        state.visible = frame.visible(at: settled.offset)
        state.revision = revision
        state.realizedRows = realized.count
        engine.scroll.commit(state, for: node.serial)
        let hint = frame.hint(at: settled.offset, followsEnd: settled.isPinned)
        engine.scroll.hints[node.serial] = hint
        // The list is evaluated again when the viewport came close to rows without views, or when rows
        // with views are far enough away to be released.
        if realized.clamped(to: hint.realize) != hint.realize || realized.clamped(to: hint.keep) != realized {
            engine.scroll.demands.insert(node.serial)
        }
        box.children = state.visible.map { visible in
            let origin = CellPoint(col: 0, row: visible.row)
            return PlacedBox(origin: origin, proposal: rowProposal, box: rows[visible.index - realized.lowerBound])
        }
        box.clips = true
        box.isScrollRegion = true
        return box
    }

    /// The rows that were visible in the last layout, still exist and have views, with their new indices.
    private func carried(from state: ScrollState) -> [CarriedRow] {
        state.visible.compactMap { row in
            guard let index = currentIndex(of: row, at: state.revision), realized.contains(index) else {
                return nil
            }
            return CarriedRow(key: row.key, index: index, row: row.row)
        }
    }

    private func currentIndex(of row: VisibleRow, at seen: UInt64) -> Int? {
        if seen == revision { return row.index }
        if seen == baseRevision { return diff.newIndex(ofOld: row.index, key: row.key) }
        // The list changed more than once since it was laid out. This does not happen while every
        // evaluation is followed by a layout.
        return keys.firstIndex(of: row.key)
    }
}

/// Row positions of a list in one layout.
///
/// A row without a view counts as one row high. The rows with views are measured, so positions inside
/// the realized range are exact relative to each other, and anchoring keeps the visible rows still when
/// a row outside the range turns out to have another height.
struct ListFrame {
    var count: Int
    var realized: Range<Int>
    var revision: UInt64
    var keys: [ItemKey]
    /// Top of every realized row, and after the last one the bottom of the range.
    var tops: [Int]
    var viewport: Int

    init(spec: ListSpec, heights: [Int], viewport: Int) {
        count = spec.keys.count
        realized = spec.realized
        revision = spec.revision
        keys = spec.keys
        self.viewport = viewport
        var top = spec.realized.lowerBound
        tops = [top]
        tops.reserveCapacity(heights.count + 1)
        for height in heights {
            top += height
            tops.append(top)
        }
    }

    var contentRows: Int { (tops.last ?? 0) + count - realized.upperBound }

    func top(of index: Int) -> Int { tops[index - realized.lowerBound] }

    func visible(at offset: Int) -> [VisibleRow] {
        realized.compactMap { index in
            let position = index - realized.lowerBound
            let row = tops[position] - offset
            let rows = tops[position + 1] - tops[position]
            guard row < viewport, row + rows > 0 else { return nil }
            return VisibleRow(key: keys[index], index: index, row: row, rows: rows)
        }
    }

    /// Index of the row that covers `line` of the content.
    func index(at line: Int) -> Int {
        let bottom = tops.last ?? realized.lowerBound
        if line < tops[0] { return max(0, line) }
        if line >= bottom { return min(count - 1, realized.upperBound + line - bottom) }
        var low = 0
        var high = tops.count - 1
        while low + 1 < high {
            let middle = (low + high) / 2
            if tops[middle] <= line {
                low = middle
            } else {
                high = middle
            }
        }
        return realized.lowerBound + low
    }

    func hint(at offset: Int, followsEnd: Bool) -> ListWindowHint {
        let all = 0..<count
        guard !keys.isEmpty else {
            return ListWindowHint(
                revision: revision, realize: all, keep: all, viewportRows: viewport, followsEnd: followsEnd)
        }
        let first = index(at: offset)
        let last = max(first, index(at: offset + max(viewport, 1) - 1))
        let margin = LazyListMetrics.rows(LazyListMetrics.lazyMargin, of: viewport)
        let keep = LazyListMetrics.rows(LazyListMetrics.lazyKeep, of: viewport)
        return ListWindowHint(
            revision: revision,
            realize: ((first - margin)..<(last + 1 + margin)).clamped(to: all),
            keep: ((first - keep)..<(last + 1 + keep)).clamped(to: all),
            viewportRows: viewport, followsEnd: followsEnd
        )
    }
}
