/// A set of slot indices stored as 64-bit words.
///
/// Only the words between the lowest and the highest member are kept: `offset` is the index of the first
/// word, and neither the first nor the last stored word is zero. Two masks that hold the same members are
/// therefore equal, and `intersects(_:)` visits only the words both masks cover.
public struct SlotMask: Sendable, Equatable {
    private static let bitsPerWord = 64

    /// Index of the word stored at `words[0]`. Zero while the mask is empty.
    public private(set) var offset = 0
    public private(set) var words: [UInt64] = []

    public init() {}

    public init(slot index: Int) {
        insert(index)
    }

    public init(slots indices: some Sequence<Int>) {
        for index in indices {
            insert(index)
        }
    }

    public var isEmpty: Bool { words.isEmpty }

    /// Number of slots in the mask.
    public var count: Int {
        words.reduce(0) { $0 + $1.nonzeroBitCount }
    }

    /// The members in increasing order.
    public var indices: [Int] {
        var result: [Int] = []
        for (position, word) in words.enumerated() {
            var remaining = word
            while remaining != 0 {
                let bit = remaining.trailingZeroBitCount
                result.append((offset + position) * Self.bitsPerWord + bit)
                remaining &= remaining - 1
            }
        }
        return result
    }

    public func contains(_ index: Int) -> Bool {
        guard index >= 0 else { return false }
        let position = index / Self.bitsPerWord - offset
        guard words.indices.contains(position) else { return false }
        return words[position] & Self.bit(index) != 0
    }

    public mutating func insert(_ index: Int) {
        precondition(index >= 0, "slot indices are not negative")
        let word = index / Self.bitsPerWord
        reserve(first: word, last: word)
        words[word - offset] |= Self.bit(index)
    }

    public mutating func formUnion(_ other: Self) {
        guard !other.isEmpty else { return }
        reserve(first: other.offset, last: other.offset + other.words.count - 1)
        let shift = other.offset - offset
        for (position, word) in other.words.enumerated() {
            words[position + shift] |= word
        }
    }

    public func union(_ other: Self) -> Self {
        var result = self
        result.formUnion(other)
        return result
    }

    /// True when the masks share a member. Costs one `AND` per word in the overlapping range.
    public func intersects(_ other: Self) -> Bool {
        let first = max(offset, other.offset)
        let last = min(offset + words.count, other.offset + other.words.count)
        var word = first
        while word < last {
            if words[word - offset] & other.words[word - other.offset] != 0 { return true }
            word += 1
        }
        return false
    }

    private static func bit(_ index: Int) -> UInt64 {
        1 << UInt64(index % bitsPerWord)
    }

    /// Grows the stored range so it covers the words `first...last`. Every caller then sets a bit in both
    /// end words, which keeps them non-zero.
    private mutating func reserve(first: Int, last: Int) {
        if words.isEmpty {
            offset = first
            words = Array(repeating: 0, count: last - first + 1)
            return
        }
        if first < offset {
            words.insert(contentsOf: repeatElement(0, count: offset - first), at: 0)
            offset = first
        }
        let end = offset + words.count
        if last >= end {
            words.append(contentsOf: repeatElement(0, count: last - end + 1))
        }
    }
}
