import Testing

@testable import ABTUI

@Suite struct StackLayoutTests {
    @Test func stacksPlaceChildrenAlongTheirAxis() {
        var driver = TestDriver(cols: 10, rows: 4) {
            VStack {
                Text("top")
                HStack(spacing: 2) {
                    Text("a")
                    Text("b")
                }
                Text("bottom")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["top", "a  b", "bottom", ""])
    }

    @Test func spacerTakesTheSpaceLeftOver() {
        var driver = TestDriver(cols: 10, rows: 3) {
            VStack {
                HStack(spacing: 0) {
                    Text("L")
                    Spacer()
                    Text("R")
                }
                Spacer()
                Text("end")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["L        R", "", "end"])
    }

    @Test func growWeightsShareTheExtraSpace() {
        var driver = TestDriver(cols: 9, rows: 1) {
            HStack(spacing: 0) {
                Text("a").grow(1)
                Text("b").grow(3)
                Text("c")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["a  b    c"])
        #expect(StackFlow.grow([1, 1, 1], weights: [1, 3, 0], extra: 6) == [3, 5, 1])
        #expect(StackFlow.grow([2, 2], weights: [0, 0], extra: 6) == [2, 2])
    }

    @Test func alignmentPlacesChildrenAcrossTheStack() {
        var trailing = TestDriver(cols: 6, rows: 2) {
            VStack(alignment: .trailing) {
                Text("ab")
                Text("abcd")
            }
        }
        trailing.render()
        #expect(trailing.plainLines() == ["  ab", "abcd"])

        var bottom = TestDriver(cols: 6, rows: 2) {
            HStack(alignment: .bottom) {
                Text("a\nb")
                Text("c")
            }
        }
        bottom.render()
        #expect(bottom.plainLines() == ["a", "b c"])
    }

    @Test func dividerRunsAcrossTheStack() {
        var driver = TestDriver(cols: 7, rows: 3) {
            VStack {
                HStack {
                    Text("a")
                    Divider()
                    Text("b")
                }
                Divider()
                Text("c")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["a │ b", "───────", "c"])
    }

    @Test func aSqueezedTextWrapsAndItsNeighbourFollowsTheUsedWidth() {
        var driver = TestDriver(cols: 8, rows: 3) {
            HStack {
                Text("one two three")
                Text("x")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["one   x", "two", "three"])
    }
}

@Suite struct PriorityShrinkTests {
    @Test func theLowerPriorityChildGivesUpSpaceFirst() {
        var driver = TestDriver(cols: 30, rows: 1) {
            HStack(spacing: 1) {
                Text("https://example.test/a/very/long/path").lineLimit(1)
                Text("headless · AGENT").lineLimit(1).priority(1)
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["https://exam… headless · AGENT"])

        // Narrower than the high-priority child alone: the low one is at its minimum, then the high one
        // shrinks too.
        driver.render(cols: 12)
        #expect(driver.plainLines() == ["… headless …"])
    }

    @Test func equalPrioritiesAreLevelledFromTheLongestDown() {
        var driver = TestDriver(cols: 13, rows: 1) {
            HStack(spacing: 1) {
                Text("aaaaaaaaaa").lineLimit(1)
                Text("bbbbbb").lineLimit(1)
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["aaaaa… bbbbbb"])
    }

    @Test func shrinkLevelsOneGroupAndRespectsMinimums() {
        func demands(_ lengths: [Int], minimum: Int = 1) -> [ShrinkDemand] {
            lengths.map { ShrinkDemand(length: $0, minimum: minimum) }
        }
        let same = [0, 0, 0]
        #expect(StackFlow.shrink(demands([10, 4, 6]), priorities: same, deficit: 4) == [6, 4, 6])
        #expect(StackFlow.shrink(demands([10, 4, 6]), priorities: same, deficit: 8) == [4, 4, 4])
        #expect(StackFlow.shrink(demands([10, 4, 6]), priorities: same, deficit: 9) == [4, 3, 4])
        #expect(StackFlow.shrink(demands([10, 4, 6]), priorities: same, deficit: 100) == [1, 1, 1])
        #expect(StackFlow.shrink(demands([10, 4, 6]), priorities: [1, 0, 0], deficit: 5) == [10, 2, 3])
        #expect(StackFlow.shrink(demands([10, 4, 6]), priorities: [1, 0, 0], deficit: 12) == [6, 1, 1])
        #expect(StackFlow.shrink(demands([5, 5], minimum: 5), priorities: [0, 0], deficit: 3) == [5, 5])
    }

    @Test func shrinkRemovesExactlyTheDeficitForManyChildren() {
        var generator = SeededGenerator(seed: 42)
        let count = 20_000
        let lengths = (0..<count).map { _ in Int.random(in: 1...40, using: &generator) }
        let priorities = (0..<count).map { _ in Int.random(in: 0...5, using: &generator) }
        let demands = lengths.map { ShrinkDemand(length: $0, minimum: 1) }
        let total = lengths.reduce(0, +)
        let deficit = total / 3
        let result = StackFlow.shrink(demands, priorities: priorities, deficit: deficit)
        #expect(result.reduce(0, +) == total - deficit)
        #expect(zip(result, lengths).allSatisfy { $0 >= 1 && $0 <= $1 })
        // Nothing with a higher priority shrank while a lower one still had room.
        let lowestUntouched = zip(result, zip(lengths, priorities))
            .filter { $0.0 > 1 }
            .map(\.1.1)
            .min() ?? 0
        let highestShrunk = zip(result, zip(lengths, priorities))
            .filter { $0.0 < $0.1.0 }
            .map(\.1.1)
            .max() ?? 0
        #expect(highestShrunk <= lowestUntouched)
    }
}

@Suite struct ContainerLayoutTests {
    @Test func paddingAndBorderWrapTheirContent() {
        var driver = TestDriver(cols: 8, rows: 5) {
            Text("hi").padding(1).border()
        }
        driver.render()
        #expect(driver.plainLines() == ["┌────┐", "│    │", "│ hi │", "│    │", "└────┘"])
    }

    @Test func frameFixesAlignsAndClips() {
        var driver = TestDriver(cols: 12, rows: 3) {
            VStack {
                Text("abc").frame(width: 7, alignment: .trailing)
                Text("abcdefghij").lineLimit(1).frame(width: 4)
                HStack(spacing: 0) {
                    Text("a").frame(maxWidth: .max, alignment: .center)
                    Text("|")
                }
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["    abc", "abc…", "     a     |"])
    }

    @Test func gridFillsRowsOfEqualColumns() {
        var driver = TestDriver(cols: 9, rows: 2) {
            Grid(columns: 2, spacing: 1) {
                Text("a")
                Text("bb")
                Text("ccc")
                Text("d")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["a    bb", "ccc  d"])
    }

    @Test func zstackDrawsLaterChildrenOnTop() {
        var driver = TestDriver(cols: 5, rows: 1) {
            ZStack(alignment: .center) {
                Text("-----")
                Text("X")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["--X--"])
    }

    @Test func viewThatFitsPicksTheFirstChildThatFits() {
        var driver = TestDriver(cols: 12, rows: 1) {
            ViewThatFits {
                Text("a long label")
                Text("short")
                Text("s")
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["a long label"])
        driver.render(cols: 8)
        #expect(driver.plainLines() == ["short"])
        driver.render(cols: 3)
        #expect(driver.plainLines() == ["s"])
        driver.render(cols: 30)
        #expect(driver.plainLines() == ["a long label"])
    }

    @Test func backgroundFillsItsRectangle() {
        var driver = TestDriver(cols: 6, rows: 1) {
            Text("ab").padding(horizontal: 1).background(.blue)
        }
        driver.render()
        let styles = (0..<6).map { driver.cells[col: $0, row: 0].style.background }
        #expect(styles == [.blue, .blue, .blue, .blue, nil, nil])
        #expect(driver.plainLines() == [" ab"])
    }
}

@Suite struct RelayoutBoundaryTests {
    private static func makeDriver(rows: Int) -> (driver: TestDriver, slots: [SlotID<String>]) {
        var store = SlotStore()
        let slots = (0..<rows).map { store.makeSlot("row \($0)") }
        let driver = TestDriver(store: store, cols: 24, rows: rows + 4) {
            VStack {
                ForEach(0..<rows) { index in
                    HStack {
                        Text("•")
                        SlotScope { reader in Text(reader[slots[index]]) }
                    }
                }
            }
        }
        return (driver, slots)
    }

    @Test func aChildThatKeepsItsSizeIsTheOnlyNodeLaidOut() {
        var (driver, slots) = Self.makeDriver(rows: 40)
        driver.render()
        #expect(driver.counters.layoutVisits > 120)

        driver.store.set(slots[17], to: "ROW 17")
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 1)
        #expect(driver.counters.shapedTexts == 1)
        // Only the text was laid out. Its scope, row, column and the root kept their results because the
        // text answered its old proposals with its old size, and no sibling was visited.
        #expect(driver.counters.layoutVisits == 1)
        #expect(driver.plainLines()[17] == "• ROW 17")
        #expect(driver.counters.dirtyCells == 3)
    }

    @Test func aChildThatChangesSizeRelaysOutItsAncestorsButNotItsSiblings() {
        var (driver, slots) = Self.makeDriver(rows: 40)
        driver.render()

        driver.store.set(slots[17], to: "a longer row seventeen that wraps")
        driver.render()
        // The text and its scope at their natural width and again at the squeezed width, the bullet
        // offered the new row height, then the row, the column and the root. The other 39 rows answer
        // from the cache.
        #expect(driver.counters.layoutVisits == 8)
        #expect(driver.counters.shapedTexts == 2)
        let shown = Array(driver.plainLines()[16...19])
        #expect(shown == ["• row 16", "• a longer row seventeen", "  that wraps", "• row 18"])
    }

    @Test func noChangeMeansNoLayoutAtAll() {
        var (driver, _) = Self.makeDriver(rows: 10)
        driver.render()
        let frame = driver.render()
        #expect(driver.counters == PassCounters())
        #expect(frame.isEmpty)
    }

    @Test func aResizeUsesTheTextCacheForRowsThatStillFit() {
        var (driver, _) = Self.makeDriver(rows: 10)
        driver.render()
        driver.render(cols: 30)
        #expect(driver.counters.shapedTexts == 0)
        #expect(driver.counters.evaluatedSubtrees == 0)
        #expect(driver.plainLines()[3] == "• row 3")
    }
}

@Suite struct GeometryTests {
    @Test func geometryIsWrittenAndReadInTheSameRender() {
        var store = SlotStore()
        let rect = store.makeSlot(CellRect.zero)
        var driver = TestDriver(store: store, cols: 20, rows: 3) {
            VStack {
                Text("header")
                HStack {
                    Text("ab")
                    Text("target").geometry(rect.binding)
                }
                SlotScope { reader in
                    let value = reader[rect]
                    Text("\(value.origin.col),\(value.origin.row) \(value.size.cols)x\(value.size.rows)")
                }
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["header", "ab target", "3,1 6x1"])
        #expect(driver.store.value(of: rect) == CellRect(col: 3, row: 1, cols: 6, rows: 1))

        // The rectangle is stable, so a second render writes nothing and evaluates nothing.
        driver.render()
        #expect(driver.counters == PassCounters())
    }

    @Test func layoutsThatKeepDisagreeingStopAfterTwoPasses() {
        var store = SlotStore()
        let rect = store.makeSlot(CellRect.zero)
        var driver = TestDriver(store: store, cols: 20, rows: 1) {
            SlotScope { reader in
                // Three columns wide when it was five, and five when it was three.
                Text(reader[rect].size.cols == 3 ? "abcde" : "abc").geometry(rect.binding)
            }
        }
        for _ in 0..<6 {
            driver.render()
            #expect(driver.counters.evaluatedSubtrees <= 2)
            #expect(["abc", "abcde"].contains(driver.plainLines()[0]))
        }
    }
}
