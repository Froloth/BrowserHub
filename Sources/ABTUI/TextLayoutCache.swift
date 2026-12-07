/// A bounded least-recently-used cache of shaped text.
///
/// One entry is a text wrapped at one width. It answers every request whose width lies between the
/// columns the text used and the width it was wrapped at (see `ShapedText.reusableFrom`), so a box that
/// is offered slightly different widths from frame to frame is shaped once.
///
/// Entries form a doubly linked list threaded through an array, which makes a hit, an insert and an
/// eviction constant-time and the eviction order a pure function of the request order.
public struct TextLayoutCache: Sendable {
    public static let defaultCapacity = 4096

    private struct Key: Hashable {
        var text: String
        var lineLimit: Int
    }

    private struct Entry {
        var key: Key
        var shaped: ShapedText
        /// Index of the entry used just before this one, or -1 at the old end.
        var older: Int
        /// Index of the entry used just after this one, or -1 at the new end.
        var newer: Int
    }

    public let capacity: Int
    /// Requests answered from the cache since the last `resetCounters()`.
    public private(set) var hits = 0
    /// Requests that had to be shaped since the last `resetCounters()`.
    public private(set) var misses = 0

    /// While this is set, a request the cache cannot answer is recorded here and answered with an
    /// estimate. A dry layout run uses it to find the texts worth shaping ahead of the real run.
    var deferred: [TextShapeRequest]?

    private var entries: [Entry] = []
    private var index: [Key: [Int]] = [:]
    private var newest = -1
    private var oldest = -1

    public init(capacity: Int = Self.defaultCapacity) {
        precondition(capacity > 0, "a cache holds at least one entry")
        self.capacity = capacity
    }

    public var count: Int { entries.count }

    public mutating func resetCounters() {
        hits = 0
        misses = 0
    }

    /// Returns the cached shape for `request` or shapes it and stores the result.
    public mutating func shape(_ request: TextShapeRequest) -> ShapedText {
        if let position = position(for: request) {
            hits += 1
            touch(position)
            return entries[position].shaped
        }
        if deferred != nil {
            deferred?.append(request)
            return Self.estimate(request)
        }
        misses += 1
        let shaped = TextShaper.shape(request)
        insert(shaped, for: request)
        return shaped
    }

    /// True when `request` would be answered without shaping.
    public func contains(_ request: TextShapeRequest) -> Bool {
        position(for: request) != nil
    }

    /// Stores a result shaped elsewhere, for example on another task. Counts as neither hit nor miss.
    public mutating func insert(_ shaped: ShapedText, for request: TextShapeRequest) {
        guard position(for: request) == nil else { return }
        let key = Key(text: request.text, lineLimit: request.lineLimit)
        let entry = Entry(key: key, shaped: shaped, older: newest, newer: -1)
        let position: Int
        if entries.count < capacity {
            position = entries.count
            entries.append(entry)
        } else {
            position = oldest
            evict(position)
            entries[position] = Entry(key: key, shaped: shaped, older: newest, newer: -1)
        }
        link(position)
        index[key, default: []].append(position)
    }

    /// A stand-in with about the size the text will have: as wide as it is or as the width allows, and
    /// as many lines as that takes.
    private static func estimate(_ request: TextShapeRequest) -> ShapedText {
        let width = GraphemeWidth.width(of: request.text)
        let cols = min(width, max(1, request.maxWidth))
        var rows = width == 0 ? 1 : (width + cols - 1) / cols
        if request.lineLimit > 0 { rows = min(rows, request.lineLimit) }
        let line = ShapedLine(text: "", cols: cols)
        return ShapedText(
            lines: Array(repeating: line, count: rows), usedCols: cols, maxWidth: request.maxWidth,
            isTruncated: false
        )
    }

    private func position(for request: TextShapeRequest) -> Int? {
        let key = Key(text: request.text, lineLimit: request.lineLimit)
        guard let candidates = index[key] else { return nil }
        return candidates.first { candidate in
            let shaped = entries[candidate].shaped
            return shaped.reusableFrom <= request.maxWidth && request.maxWidth <= shaped.maxWidth
        }
    }

    private mutating func touch(_ position: Int) {
        guard position != newest else { return }
        unlink(position)
        entries[position].older = newest
        entries[position].newer = -1
        link(position)
    }

    /// Makes `position` the newest entry. Its `older` field already points at the previous newest.
    private mutating func link(_ position: Int) {
        if newest >= 0 {
            entries[newest].newer = position
        }
        newest = position
        if oldest < 0 {
            oldest = position
        }
    }

    private mutating func unlink(_ position: Int) {
        let older = entries[position].older
        let newer = entries[position].newer
        if older >= 0 {
            entries[older].newer = newer
        } else {
            oldest = newer
        }
        if newer >= 0 {
            entries[newer].older = older
        } else {
            newest = older
        }
    }

    private mutating func evict(_ position: Int) {
        unlink(position)
        let key = entries[position].key
        let remaining = (index[key] ?? []).filter { $0 != position }
        index[key] = remaining.isEmpty ? nil : remaining
    }
}
