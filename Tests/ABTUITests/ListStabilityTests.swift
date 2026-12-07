import ABTUI
import Testing

/// One random change of a list and what the checks need to know about it.
private struct StreamStep {
    enum Kind: CaseIterable {
        case insert, delete, move, resize, append, scroll, width, height
    }

    var kind: Kind
    /// The viewport was moved on purpose, so no row is expected to stay.
    var scrolled = false
}

private struct ListStream {
    var harness: ListHarness
    var random: SeededGenerator
    var cols: Int
    var viewport: Int

    init(seed: UInt64, anchor: ScrollAnchor) {
        var generator = SeededGenerator(seed: seed)
        cols = Int.random(in: 18...48, using: &generator)
        viewport = Int.random(in: 6...16, using: &generator)
        let count = Int.random(in: 0...260, using: &generator)
        var sizes = SeededGenerator(seed: seed ^ 0xA5A5)
        harness = ListHarness(count: count, anchor: anchor, cols: cols, rows: viewport) { _ in
            Int.random(in: 0...14, using: &sizes)
        }
        random = generator
    }

    /// An index near the viewport: above it, inside it or below it.
    private mutating func index(upTo limit: Int) -> Int {
        guard limit > 0 else { return 0 }
        let visible = harness.info.visibleRows
        let first = visible.first?.index ?? 0
        let last = visible.last?.index ?? 0
        let low = max(0, first - 30)
        let high = min(limit, last + 30)
        return low >= high ? Int.random(in: 0...limit, using: &random) : Int.random(in: low...high, using: &random)
    }

    mutating func step() -> StreamStep {
        var step = StreamStep(kind: StreamStep.Kind.allCases.randomElement(using: &random) ?? .append)
        switch step.kind {
        case .scroll:
            step.scrolled = true
            harness.driver.scroll(id: ListHarness.listID, randomMotion())
        case .width:
            cols = Int.random(in: 12...60, using: &random)
        case .height:
            viewport = Int.random(in: 4...20, using: &random)
        default:
            harness.rows = edited(harness.rows, by: step.kind)
        }
        harness.commit(cols: cols, viewport: viewport)
        return step
    }

    private mutating func edited(_ items: [StreamRow], by kind: StreamStep.Kind) -> [StreamRow] {
        var rows = items
        switch kind {
        case .insert:
            let at = index(upTo: rows.count)
            for _ in 0..<Int.random(in: 1...24, using: &random) {
                rows.insert(harness.makeRow(words: Int.random(in: 0...14, using: &random)), at: at)
            }
        case .delete:
            let at = index(upTo: rows.count)
            rows.removeSubrange(at..<min(rows.count, at + Int.random(in: 1...12, using: &random)))
        case .move:
            guard rows.count > 1 else { break }
            let row = rows.remove(at: index(upTo: rows.count - 1))
            rows.insert(row, at: index(upTo: rows.count))
        case .resize:
            guard !rows.isEmpty else { break }
            rows[index(upTo: rows.count - 1)].words = Int.random(in: 0...30, using: &random)
        default:
            rows.append(harness.makeRow(words: Int.random(in: 0...14, using: &random)))
        }
        return rows
    }

    private mutating func randomMotion() -> ScrollMotion {
        switch Int.random(in: 0...9, using: &random) {
        case 0: return .top
        case 1: return .bottom
        case 2, 3: return .pages(Bool.random(using: &random) ? 1 : -1)
        default: return .rows(Int.random(in: -40...40, using: &random))
        }
    }
}

@Suite("List viewport stability under random streams")
struct ListStabilityTests {
    private static let seeds: [UInt64] = (1...120).map { UInt64($0) &* 0x9E37_79B9 }

    @Test("an anchored visible row moves 0 cells and rows never overlap or leave the viewport", arguments: seeds)
    func randomStream(seed: UInt64) {
        var stream = ListStream(seed: seed, anchor: seed.isMultiple(of: 3) ? .bottom : .top)
        #expect(stream.harness.structureIssues().isEmpty)
        for number in 0..<60 {
            let before = stream.harness.info
            let step = stream.step()
            let after = stream.harness.info
            let structure = stream.harness.structureIssues()
            #expect(structure.isEmpty, "seed \(seed) step \(number) \(step.kind): \(structure)")
            guard !step.scrolled else { continue }
            let anchoring = AnchorCheck.issues(before: before, after: after, rows: stream.harness.rows)
            #expect(anchoring.isEmpty, "seed \(seed) step \(number) \(step.kind): \(anchoring)")
        }
    }

    @Test("a bottom-pinned list follows streamed rows, unpins on scroll up and pins again at the bottom")
    func bottomPinnedStreaming() throws {
        var harness = ListHarness(count: 3, anchor: .bottom, cols: 24, rows: 8)
        var random = SeededGenerator(seed: 7)
        for _ in 0..<80 {
            // A stream appends a row or lets the last row grow.
            if Bool.random(using: &random) || harness.rows.isEmpty {
                harness.rows.append(harness.makeRow(words: Int.random(in: 0...3, using: &random)))
            } else {
                harness.rows[harness.rows.count - 1].words += Int.random(in: 1...6, using: &random)
            }
            harness.commit()
            let info = harness.info
            #expect(info.isPinned)
            #expect(info.offset == info.maxOffset)
            let last = try #require(info.visibleRows.last)
            #expect(last.index == harness.rows.count - 1)
            #expect(last.row + last.rows == min(info.viewportRows, info.contentRows))
            #expect(harness.structureIssues().isEmpty)
        }

        harness.driver.handle(event: .mouse(TUIMouseEvent(kind: .wheelUp, position: CellPoint(col: 2, row: 2))))
        harness.driver.render()
        let unpinned = harness.info
        #expect(!unpinned.isPinned)
        #expect(unpinned.offset == unpinned.maxOffset - InputRouter.wheelRows)

        for _ in 0..<20 {
            harness.rows.append(harness.makeRow(words: Int.random(in: 0...9, using: &random)))
            harness.commit()
            #expect(!harness.info.isPinned)
            #expect(harness.info.visibleRows == unpinned.visibleRows)
            #expect(harness.structureIssues().isEmpty)
        }

        harness.scroll(.rows(-2))
        #expect(!harness.info.isPinned)
        harness.driver.handle(event: .key(.end))
        harness.driver.render()
        #expect(harness.info.isPinned)
        harness.rows.append(harness.makeRow(words: 12))
        harness.commit()
        #expect(harness.info.isPinned)
        #expect(harness.info.visibleRows.last?.index == harness.rows.count - 1)
        #expect(harness.structureIssues().isEmpty)
    }

    @Test("a width change rewraps the rows around the anchored row", arguments: [.top, .bottom] as [ScrollAnchor])
    func widthChanges(anchor: ScrollAnchor) throws {
        var harness = ListHarness(count: 300, anchor: anchor, cols: 40, rows: 10) { $0 % 17 }
        harness.scroll(.rows(anchor == .top ? 137 : -211))
        for cols in [22, 61, 13, 40, 9, 80, 31] {
            let before = harness.info
            let top = try #require(before.visibleRows.first)
            harness.commit(cols: cols)
            let after = harness.info
            #expect(after.row(of: top.key) == top.row, "the anchored row moved at \(cols) columns")
            #expect(after.anchor == top.key)
            #expect(!after.wasClamped)
            #expect(harness.structureIssues().isEmpty, "\(harness.structureIssues())")
        }
    }
}
