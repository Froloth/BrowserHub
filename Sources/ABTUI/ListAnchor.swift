/// A row that was on screen in the previous layout and still exists.
struct CarriedRow: Sendable, Equatable {
    var key: ItemKey
    /// Index of the row in the current list.
    var index: Int
    /// Row of the viewport its top was on. Negative when the row started above the viewport.
    var row: Int
}

/// Picks the row that stays still when a list changes.
///
/// After rows are inserted, removed, resized or moved, some of the rows that were visible are still in
/// the list. Among them, the rows that kept their relative order form a longest increasing subsequence
/// of their new indices; rows outside it were moved. The topmost row of that subsequence is the anchor:
/// the scroll offset is set so its top stays on the same viewport row.
public enum ListAnchor {
    /// Positions in `values` of one longest strictly increasing subsequence, in increasing order.
    /// Patience sorting with predecessor links: `O(n log n)`.
    public static func longestIncreasingSubsequence(_ values: [Int]) -> [Int] {
        // tails[length - 1] is the position of the smallest value that ends a subsequence of that length.
        var tails: [Int] = []
        var predecessors = Array(repeating: -1, count: values.count)
        for (position, value) in values.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if values[tails[middle]] < value {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            if low > 0 { predecessors[position] = tails[low - 1] }
            if low == tails.count {
                tails.append(position)
            } else {
                tails[low] = position
            }
        }
        var result: [Int] = []
        var position = tails.last ?? -1
        while position >= 0 {
            result.append(position)
            position = predecessors[position]
        }
        return result.reversed()
    }

    /// The topmost carried row that kept its place in the order. `carried` is in the old screen order.
    static func choose(_ carried: [CarriedRow]) -> CarriedRow? {
        longestIncreasingSubsequence(carried.map(\.index)).first.map { carried[$0] }
    }
}
