/// How far a lazy list realizes rows around its viewport, in viewport heights.
public enum LazyListMetrics {
    /// Rows within this many viewports above and below the viewport are realized.
    public static let lazyMargin = 1.5
    /// Realized rows further than this many viewports from the viewport are released.
    public static let lazyKeep = 4.0
    /// Rows realized before the first layout has told the list how tall its viewport is.
    public static let bootstrapRows = 64
    /// The most rows one evaluation realizes for a viewport of `viewportRows`.
    public static func prefetchLimit(viewportRows: Int) -> Int {
        max(bootstrapRows, viewportRows * 12)
    }

    static func rows(_ viewports: Double, of viewportRows: Int) -> Int {
        Int((Double(viewportRows) * viewports).rounded(.up))
    }
}

/// What the last layout of a list wants realized. Indices refer to the keys of that layout.
struct ListWindowHint: Sendable, Equatable {
    /// Revision of the list the indices belong to.
    var revision: UInt64
    var realize: Range<Int>
    var keep: Range<Int>
    var viewportRows: Int
    /// The list is pinned to its end, so the window moves with the end when rows are appended.
    var followsEnd: Bool
}

/// The difference between two key lists, found from both ends.
///
/// Keys that are equal at the start and at the end of both lists are skipped by comparison alone. Only
/// the keys between them are hashed, so the cost of everything but the two scans is `O(edit)`.
struct ListDiff: Sendable, Equatable {
    var oldCount: Int
    var newCount: Int
    /// Length of the common prefix.
    var prefix: Int
    /// Length of the common suffix after the prefix.
    var suffix: Int
    /// New index of every key in the changed middle of the new list.
    var newMiddle: [ItemKey: Int] = [:]
    /// Old index of every key in the changed middle of the old list.
    var oldMiddle: [ItemKey: Int] = [:]

    static func identity(count: Int) -> Self {
        Self(oldCount: count, newCount: count, prefix: count, suffix: 0)
    }

    init(oldCount: Int, newCount: Int, prefix: Int, suffix: Int) {
        self.oldCount = oldCount
        self.newCount = newCount
        self.prefix = prefix
        self.suffix = suffix
    }

    /// True when both lists hold the same keys in the same order.
    var isIdentity: Bool { prefix == oldCount && prefix == newCount }

    init(old: [ItemKey], new: [ItemKey]) {
        let shorter = min(old.count, new.count)
        var head = 0
        while head < shorter, old[head] == new[head] {
            head += 1
        }
        var tail = 0
        while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] {
            tail += 1
        }
        self.init(oldCount: old.count, newCount: new.count, prefix: head, suffix: tail)
        for index in prefix..<(new.count - suffix) {
            newMiddle[new[index]] = index
        }
        for index in prefix..<(old.count - suffix) {
            oldMiddle[old[index]] = index
        }
    }

    /// Where the row at `index` of the old list is now, or nil when it was removed.
    func newIndex(ofOld index: Int, key: ItemKey) -> Int? {
        if index < prefix { return index }
        if index >= oldCount - suffix { return index + newCount - oldCount }
        return newMiddle[key]
    }

    /// Where the row at `index` of the new list was before, or nil when it is new.
    func oldIndex(ofNew index: Int, key: ItemKey) -> Int? {
        if index < prefix { return index }
        if index >= newCount - suffix { return index + oldCount - newCount }
        return oldMiddle[key]
    }
}

/// What the previous evaluation of a list realized and what its layout asked for.
struct PreviousList: Sendable {
    var keys: [ItemKey]
    var realized: Range<Int>
    var revision: UInt64
    var hint: ListWindowHint?
}

/// Decides which rows of a list are realized.
enum ListReconciler {
    /// The index range to realize in a list of `count` rows.
    static func plan(count: Int, anchor: ScrollAnchor, previous: PreviousList?, diff: ListDiff) -> Range<Int> {
        guard let previous else {
            let rows = min(count, LazyListMetrics.bootstrapRows)
            return anchor == .bottom ? (count - rows)..<count : 0..<rows
        }
        let hint = previous.hint.flatMap { $0.revision == previous.revision ? $0 : nil }
        let viewport = hint?.viewportRows ?? 0
        let limit = LazyListMetrics.prefetchLimit(viewportRows: viewport)
        let wanted = (hint?.realize ?? previous.realized).clamped(to: 0..<previous.keys.count)
        let reachesEnd = anchor == .bottom && previous.realized.upperBound == previous.keys.count
        let followsEnd = hint?.followsEnd ?? reachesEnd
        var target: Range<Int>
        if followsEnd {
            let margin = LazyListMetrics.rows(LazyListMetrics.lazyMargin, of: viewport)
            let span = max(wanted.count, viewport + margin)
            target = max(0, count - span)..<count
        } else {
            target = chain(wanted, previous, diff) ?? shifted(wanted, into: count)
        }
        var range = target
        let keepable = previous.realized.clamped(to: hint?.keep ?? previous.realized)
        if let kept = chain(keepable, previous, diff), kept.upperBound >= target.lowerBound,
            target.upperBound >= kept.lowerBound {
            range = min(kept.lowerBound, target.lowerBound)..<max(kept.upperBound, target.upperBound)
        }
        if range.count > limit { range = target }
        if range.count > limit {
            range = followsEnd ? (range.upperBound - limit)..<range.upperBound
                : range.lowerBound..<(range.lowerBound + limit)
        }
        return range.clamped(to: 0..<count)
    }

    /// The new index range spanned by the rows of `old` that still exist and kept their order. A row
    /// that was moved away does not stretch the range.
    private static func chain(_ old: Range<Int>, _ previous: PreviousList, _ diff: ListDiff) -> Range<Int>? {
        let valid = old.clamped(to: 0..<previous.keys.count)
        let survivors = valid.compactMap { diff.newIndex(ofOld: $0, key: previous.keys[$0]) }
        let ordered = ListAnchor.longestIncreasingSubsequence(survivors)
        guard let first = ordered.first, let last = ordered.last else { return nil }
        return survivors[first]..<(survivors[last] + 1)
    }

    /// The same window in a list of another length, when none of its rows is left.
    private static func shifted(_ old: Range<Int>, into count: Int) -> Range<Int> {
        let length = min(old.count, count)
        let start = min(old.lowerBound, count - length)
        return start..<(start + length)
    }
}
