@testable import ABTUI
import Testing

/// One row of a test list. Its text wraps, so its height depends on the words and on the list width.
struct StreamRow: Sendable, Equatable {
    var id: Int
    var words: Int

    var body: String { "#\(id)" + String(repeating: " word", count: words) }
}

/// A screen that is one list, with the items the list shows and the checks every frame must pass.
struct ListHarness {
    static let listID = "list"

    var driver: TestDriver
    let slot: SlotID<[StreamRow]>
    var rows: [StreamRow]
    var nextID: Int

    init(count: Int, anchor: ScrollAnchor, cols: Int, rows viewport: Int, words: (Int) -> Int = { _ in 0 }) {
        var store = SlotStore()
        let initial = (0..<count).map { StreamRow(id: $0, words: words($0)) }
        let items = store.makeSlot(initial)
        slot = items
        rows = initial
        nextID = count
        driver = TestDriver(store: store, cols: cols, rows: viewport) {
            SlotScope { slots in
                List(slots[items], id: \.id, anchor: anchor) { row in
                    Text(row.body)
                }
                .id(Self.listID)
            }
        }
        driver.render()
    }

    var info: ScrollInfo {
        driver.scrollInfo(ofID: Self.listID) ?? ScrollInfo.missing
    }

    /// Shows `rows` and renders one frame.
    mutating func commit(cols: Int? = nil, viewport: Int? = nil) {
        driver.store.set(slot, to: rows)
        driver.render(cols: cols, rows: viewport)
    }

    mutating func scroll(_ motion: ScrollMotion) {
        driver.scroll(id: Self.listID, motion)
        driver.render()
    }

    mutating func makeRow(words: Int) -> StreamRow {
        defer { nextID += 1 }
        return StreamRow(id: nextID, words: words)
    }

    /// What is wrong with the frame, independent of how it came about: rows out of bounds, rows that
    /// overlap or leave a gap, an uncovered viewport, or a screen that does not show the rows.
    func structureIssues() -> [String] {
        let state = info
        var issues: [String] = []
        if state.offset < 0 || state.offset > state.maxOffset {
            issues.append("offset \(state.offset) is outside 0...\(state.maxOffset)")
        }
        if state.realizedRows > LazyListMetrics.prefetchLimit(viewportRows: state.viewportRows) {
            issues.append("\(state.realizedRows) rows have views")
        }
        for (previous, next) in zip(state.visibleRows, state.visibleRows.dropFirst()) {
            if next.index != previous.index + 1 {
                issues.append("rows \(previous.index) and \(next.index) are not neighbours")
            }
            if next.row != previous.row + previous.rows { issues.append("row \(next.index) overlaps or leaves a gap") }
        }
        for row in state.visibleRows where row.row >= state.viewportRows || row.row + row.rows <= 0 {
            issues.append("row \(row.index) is outside the viewport")
        }
        if let first = state.visibleRows.first, let last = state.visibleRows.last {
            if first.row > 0, first.index > 0 { issues.append("the top of the viewport is not covered") }
            if last.row + last.rows < state.viewportRows, last.index < rows.count - 1 {
                issues.append("the bottom of the viewport is not covered")
            }
        } else if !rows.isEmpty, state.viewportRows > 0 {
            issues.append("no row is visible")
        }
        return issues + screenIssues(state)
    }

    private func screenIssues(_ info: ScrollInfo) -> [String] {
        let screen = driver.plainLines()
        var issues: [String] = []
        for row in info.visibleRows {
            guard rows.indices.contains(row.index), rows[row.index].id == Int(row.key.description) else {
                issues.append("visible row \(row.index) has key \(row.key)")
                continue
            }
            let lines = TextShaper.shape(rows[row.index].body, maxWidth: driver.size.cols).lines.map(\.text)
            if lines.count != row.rows { issues.append("row \(row.index) is \(row.rows) rows, not \(lines.count)") }
            for (offset, line) in lines.enumerated() where screen.indices.contains(row.row + offset) {
                if screen[row.row + offset] != line {
                    issues.append("screen row \(row.row + offset) shows another text")
                }
            }
        }
        return issues
    }
}

extension ScrollInfo {
    static var missing: Self {
        Self(
            offset: -1, isPinned: false, contentRows: -1, viewportRows: -1, visibleRows: [], anchor: nil,
            wasClamped: false, realizedRows: 0
        )
    }

    func row(of key: ItemKey) -> Int? {
        visibleRows.first { $0.key == key }?.row
    }

    var isAtAnEnd: Bool { offset == 0 || offset == maxOffset }
}

/// Checks that a change of the list left the viewport where it was.
enum AnchorCheck {
    /// Length of the longest increasing subsequence through each element, by the quadratic textbook
    /// method. Independent of `ListAnchor`.
    static func chainLengths(_ values: [Int]) -> [Int] {
        var ending = Array(repeating: 1, count: values.count)
        var starting = Array(repeating: 1, count: values.count)
        for index in values.indices {
            for earlier in 0..<index where values[earlier] < values[index] {
                ending[index] = max(ending[index], ending[earlier] + 1)
            }
        }
        for index in values.indices.reversed() {
            for later in (index + 1)..<values.count where values[later] > values[index] {
                starting[index] = max(starting[index], starting[later] + 1)
            }
        }
        return values.indices.map { ending[$0] + starting[$0] - 1 }
    }

    /// The rows that were visible before, still exist and belong to a longest run of rows that kept
    /// their order. One of them must be on the same screen row as before, unless the list hit an end.
    static func issues(before: ScrollInfo, after: ScrollInfo, rows: [StreamRow]) -> [String] {
        var indexByID: [Int: Int] = [:]
        for (index, row) in rows.enumerated() {
            indexByID[row.id] = index
        }
        let survivors = before.visibleRows.compactMap { row -> (row: VisibleRow, index: Int)? in
            guard let index = Int(row.key.description).flatMap({ indexByID[$0] }) else { return nil }
            return (row, index)
        }
        guard !survivors.isEmpty else { return [] }
        let lengths = chainLengths(survivors.map(\.index))
        let longest = lengths.max() ?? 0
        let ordered = zip(survivors, lengths).filter { $0.1 == longest }.map(\.0.row)
        if before.isPinned {
            guard after.isPinned, after.offset == after.maxOffset else { return ["the list lost its pin"] }
            return []
        }
        let still = ordered.filter { after.row(of: $0.key) == $0.row }
        // A row that kept its screen row may have left the viewport only by shrinking above it.
        let gone = ordered.filter { after.row(of: $0.key) == nil }
        if still.isEmpty, gone.isEmpty, !after.isAtAnEnd {
            return ["no anchored row stayed: \(ordered.map { "\($0.key)@\($0.row)" }) -> \(after.visibleRows)"]
        }
        // When nothing was moved, the topmost survivor is the anchor.
        if longest == survivors.count, let top = ordered.first, let now = after.row(of: top.key),
            now != top.row, !after.isAtAnEnd {
            return ["row \(top.key) moved from \(top.row) to \(now)"]
        }
        return []
    }
}
