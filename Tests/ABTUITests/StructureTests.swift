import ABTUI
import Testing

private struct Row: Sendable, Equatable {
    var key: Int
    var text: String
}

@Suite struct StructureTests {
    @Test func conditionalOptionalAndGroupedContentFollowsState() {
        var store = SlotStore()
        let flag = store.makeSlot(false)
        var driver = TestDriver(store: store, cols: 10, rows: 5) {
            SlotScope { reader in
                VStack {
                    if reader[flag] {
                        Text("on")
                    } else {
                        Text("off")
                    }
                    if reader[flag] {
                        Text("extra")
                    }
                    Group {
                        Text("a")
                        Text("b")
                    }
                    EmptyView()
                }
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["off", "a", "b", "", ""])

        driver.store.set(flag, to: true)
        driver.render()
        #expect(driver.plainLines() == ["on", "extra", "a", "b", ""])

        driver.store.set(flag, to: false)
        driver.render()
        #expect(driver.plainLines() == ["off", "a", "b", "", ""])
    }

    @Test func reorderedRowsKeepTheirIdentityAndTheirLayout() {
        var store = SlotStore()
        let rows = store.makeSlot((0..<30).map { Row(key: $0, text: "row number \($0)") })
        var driver = TestDriver(store: store, cols: 20, rows: 30) {
            SlotScope { reader in
                VStack {
                    ForEach(reader[rows], id: \.key) { row in
                        Text(row.text)
                    }
                }
            }
        }
        driver.render()
        #expect(driver.counters.shapedTexts == 30)

        driver.store.update(rows) { $0.reverse() }
        driver.render()
        #expect(driver.plainLines().first == "row number 29")
        #expect(driver.plainLines().last == "row number 0")
        // Every row is found again by its key, so nothing is shaped and only the column is laid out.
        #expect(driver.counters.shapedTexts == 0)
        #expect(driver.counters.reusedCachedTextLayouts == 0)
        #expect(driver.counters.layoutVisits == 1)
    }

    @Test func insertedAndRemovedRowsLeaveTheOthersCached() {
        var store = SlotStore()
        let rows = store.makeSlot((0..<10).map { Row(key: $0, text: "row \($0)") })
        var driver = TestDriver(store: store, cols: 20, rows: 12) {
            SlotScope { reader in
                VStack {
                    ForEach(reader[rows], id: \.key) { row in
                        Text(row.text)
                    }
                }
            }
        }
        driver.render()

        driver.store.update(rows) { rows in
            rows.remove(at: 2)
            rows.insert(Row(key: 99, text: "new"), at: 5)
        }
        driver.render()
        #expect(driver.plainLines().prefix(7) == ["row 0", "row 1", "row 3", "row 4", "row 5", "new", "row 6"])
        #expect(driver.counters.shapedTexts == 1)
        // The new text and the column.
        #expect(driver.counters.layoutVisits == 2)
    }

    @Test func duplicateIdentitiesAreKeptApart() {
        var store = SlotStore()
        let rows = store.makeSlot([Row(key: 1, text: "first"), Row(key: 1, text: "second")])
        var driver = TestDriver(store: store, cols: 10, rows: 3) {
            SlotScope { reader in
                VStack {
                    ForEach(reader[rows], id: \.key) { row in
                        Text(row.text)
                    }
                }
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["first", "second", ""])

        driver.store.update(rows) { $0.append(Row(key: 1, text: "third")) }
        driver.render()
        #expect(driver.plainLines() == ["first", "second", "third"])

        driver.store.update(rows) { $0[0].text = "FIRST" }
        driver.render()
        #expect(driver.plainLines() == ["FIRST", "second", "third"])
    }

    @Test func aDisabledSubtreeIsDimmedAndLeftOutOfFocusNavigation() {
        var store = SlotStore()
        let text = store.makeSlot("")
        var driver = TestDriver(store: store, cols: 12, rows: 2) {
            VStack {
                TextField("on", text: text.binding).id("on")
                VStack {
                    TextField("off", text: text.binding).id("off")
                }
                .disabled()
            }
        }
        driver.render()
        driver.handle(event: .key(.tab))
        driver.handle(event: .key(.tab))
        #expect(driver.focusedID == ItemKey("on"))
        #expect(driver.rect(ofID: "off") == nil)
        #expect(driver.cells[col: 0, row: 1].style.enabled.contains(.dim))
    }
}
