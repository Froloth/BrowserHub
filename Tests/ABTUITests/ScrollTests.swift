@testable import ABTUI
import Testing

private struct CountedRow: TUIView {
    var row: StreamRow

    var body: some TUIView {
        Text(row.body)
    }
}

@Suite("ScrollView and lazy List")
struct ScrollTests {
    @Test("the longest increasing subsequence matches the quadratic method on random input")
    func longestIncreasingSubsequence() {
        var random = SeededGenerator(seed: 11)
        for _ in 0..<300 {
            let count = Int.random(in: 0...40, using: &random)
            let values = (0..<count).map { _ in Int.random(in: 0...60, using: &random) }
            let chain = ListAnchor.longestIncreasingSubsequence(values)
            let picked = chain.map { values[$0] }
            #expect(chain == chain.sorted())
            #expect(zip(picked, picked.dropFirst()).allSatisfy { $0 < $1 })
            #expect(chain.count == (AnchorCheck.chainLengths(values).max() ?? 0))
        }
    }

    @Test("a diff hashes only the keys between the common ends and maps indices both ways")
    func listDiff() {
        let old = [1, 2, 3, 4, 5, 6, 7].map(ItemKey.integer)
        let new = [1, 2, 9, 4, 3, 6, 7].map(ItemKey.integer)
        let diff = ListDiff(old: old, new: new)
        #expect(diff.prefix == 2)
        #expect(diff.suffix == 2)
        #expect(diff.newMiddle.count == 3)
        #expect(old.indices.map { diff.newIndex(ofOld: $0, key: old[$0]) } == [0, 1, 4, 3, nil, 5, 6])
        #expect(new.indices.map { diff.oldIndex(ofNew: $0, key: new[$0]) } == [0, 1, nil, 3, 2, 5, 6])

        let appended = ListDiff(old: old, new: old + [.integer(8)])
        #expect(appended.prefix == 7)
        #expect(appended.newMiddle.count == 1)
        #expect(appended.oldMiddle.isEmpty)
        #expect(ListDiff(old: old, new: old).isIdentity)
        #expect(!appended.isIdentity)
    }

    @Test("a list of 100,000 rows has views only near the viewport, wherever it is scrolled")
    func lazyWindow() {
        var harness = ListHarness(count: 100_000, anchor: .top, cols: 30, rows: 10)
        let keep = 10 + 2 * 40
        #expect(harness.info.realizedRows <= keep)
        #expect(harness.info.contentRows == 100_000)
        #expect(harness.driver.plainLines().first == "#0")

        harness.scroll(.rows(50_000))
        #expect(harness.info.visibleRows.first?.index == 50_000)
        #expect(harness.info.realizedRows <= keep)
        #expect(harness.driver.plainLines() == (50_000..<50_010).map { "#\($0)" })
        // Rows within one and a half viewports already have views, so a small step evaluates nothing.
        harness.scroll(.rows(3))
        #expect(harness.driver.counters.shapedTexts <= 3)
        #expect(harness.driver.plainLines().first == "#50003")

        harness.scroll(.bottom)
        #expect(harness.driver.plainLines().last == "#99999")
        #expect(harness.info.realizedRows <= keep)
        harness.driver.handle(event: .key(.home))
        harness.driver.render()
        #expect(harness.info.offset == 0)
        #expect(harness.structureIssues().isEmpty)
    }

    @Test("rows with equal items are not evaluated again, and one change costs one row")
    func reconcilerSkipsEqualRows() {
        var store = SlotStore()
        let slot = store.makeSlot((0..<2000).map { StreamRow(id: $0, words: 0) })
        var driver = TestDriver(store: store, cols: 30, rows: 10) {
            SlotScope { slots in
                List(slots[slot], id: \.id) { CountedRow(row: $0) }
            }
        }
        driver.render()
        let first = driver.counters.evaluatedSubtrees
        #expect(first <= 3 + LazyListMetrics.bootstrapRows)

        driver.store.update(slot) { $0[3].words = 2 }
        driver.render()
        // The scope, the list and the changed row.
        #expect(driver.counters.evaluatedSubtrees == 3)
        #expect(driver.counters.shapedTexts == 1)
        #expect(driver.plainLines()[3] == "#3 word word")

        // A row far outside the window has no view: only the scope and the list are evaluated.
        driver.store.update(slot) { $0[1500].words = 4 }
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 2)
        #expect(driver.counters.shapedTexts == 0)
        #expect(driver.counters.dirtyCells == 0)

        driver.store.update(slot) { $0.append(StreamRow(id: 9000, words: 0)) }
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 2)
        #expect(driver.counters.dirtyCells == 0)
    }

    @Test("a row inserted above the viewport leaves every visible row where it was")
    func insertAboveKeepsRows() {
        var harness = ListHarness(count: 50, anchor: .top, cols: 30, rows: 6)
        harness.scroll(.rows(20))
        let before = harness.driver.plainLines()
        harness.rows.insert(contentsOf: (0..<7).map { StreamRow(id: 1000 + $0, words: 9) }, at: 4)
        harness.commit()
        #expect(harness.driver.plainLines() == before)
        #expect(harness.driver.counters.dirtyCells == 0)
        #expect(harness.info.anchor == .integer(20))
        #expect(harness.info.visibleRows.first?.index == 27)

        harness.rows.removeSubrange(0..<10)
        harness.commit()
        #expect(harness.driver.plainLines() == before)
        #expect(harness.driver.counters.dirtyCells == 0)
    }

    @Test("a scroll view clips content taller than itself and scrolls it by wheel and keys")
    func plainScrollView() throws {
        var store = SlotStore()
        let count = store.makeSlot(20)
        var driver = TestDriver(store: store, cols: 12, rows: 5) {
            Text("head")
            ScrollView(anchor: .bottom) {
                SlotScope { slots in
                    ForEach(0..<slots[count]) { Text("line \($0)") }
                }
            }
            .id("log")
        }
        driver.render()
        #expect(driver.plainLines() == ["head", "line 16", "line 17", "line 18", "line 19"])
        let pinned = try #require(driver.scrollInfo(ofID: "log"))
        #expect(pinned.isPinned)
        #expect(pinned.contentRows == 20)
        #expect(pinned.viewportRows == 4)

        driver.store.set(count, to: 22)
        driver.render()
        #expect(driver.plainLines().last == "line 21")

        driver.handle(event: .mouse(TUIMouseEvent(kind: .wheelUp, position: CellPoint(col: 3, row: 2))))
        driver.render()
        #expect(driver.plainLines() == ["head", "line 15", "line 16", "line 17", "line 18"])
        #expect(driver.scrollInfo(ofID: "log")?.isPinned == false)
        driver.store.set(count, to: 30)
        driver.render()
        #expect(driver.plainLines().last == "line 18")

        // The wheel over the header scrolls nothing.
        driver.handle(event: .mouse(TUIMouseEvent(kind: .wheelDown, position: CellPoint(col: 0, row: 0))))
        #expect(driver.unhandledEvents.count == 1)
        driver.handle(event: .key(.pageUp))
        driver.render()
        #expect(driver.plainLines().last == "line 15")
        driver.handle(event: .key(.end))
        driver.render()
        #expect(driver.plainLines().last == "line 29")
        #expect(driver.scrollInfo(ofID: "log")?.isPinned == true)
    }

    @Test("a list inside a scroll view takes the scroll view's anchor and id")
    func listInsideScrollView() throws {
        var store = SlotStore()
        let slot = store.makeSlot((0..<500).map { StreamRow(id: $0, words: 0) })
        var driver = TestDriver(store: store, cols: 20, rows: 6) {
            ScrollView(anchor: .bottom) {
                SlotScope { slots in
                    List(slots[slot], id: \.id) { Text($0.body) }
                }
            }
            .id("chat")
            Text("status")
        }
        driver.render()
        #expect(driver.plainLines() == ["#495", "#496", "#497", "#498", "#499", "status"])
        let info = try #require(driver.scrollInfo(ofID: "chat"))
        #expect(info.isPinned)
        #expect(info.realizedRows <= 5 + 2 * 20)
        #expect(driver.scrollRegions.count == 1)
        #expect(driver.treeDump().contains("list anchor=bottom rows=500"))
    }
}
