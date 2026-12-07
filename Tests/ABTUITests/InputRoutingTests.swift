import ABTUI
import Testing

@Suite struct InputRoutingTests {
    private static func form(_ store: inout SlotStore) -> (name: SlotID<String>, driver: TestDriver) {
        let name = store.makeSlot("")
        let other = store.makeSlot("")
        let driver = TestDriver(store: store, cols: 24, rows: 4) {
            VStack {
                TextField("Name", text: name.binding).id("name")
                TextField("Skipped", text: other.binding).id("skipped").disabled()
                Button("Save", exclusive: true) { _ in }.id("save")
                Button("Cancel") { _ in }.id("cancel")
            }
        }
        return (name, driver)
    }

    @Test func tabAndBacktabCycleThroughEnabledControls() {
        var store = SlotStore()
        var (_, driver) = Self.form(&store)
        driver.render()
        #expect(driver.focusedID == nil)

        var visited: [String] = []
        for _ in 0..<4 {
            driver.handle(event: .key(.tab))
            visited.append(driver.focusedID?.description ?? "-")
        }
        #expect(visited == ["name", "save", "cancel", "name"])

        driver.handle(event: .key(.backtab))
        #expect(driver.focusedID == ItemKey("cancel"))
    }

    @Test func typingEditsTheFocusedFieldByGrapheme() {
        var store = SlotStore()
        var (name, driver) = Self.form(&store)
        driver.render()
        driver.handle(event: .key(.tab))
        for grapheme in "a한👨‍👩‍👧‍👦" {
            driver.handle(event: .key(.character(grapheme)))
        }
        #expect(driver.store.value(of: name) == "a한👨‍👩‍👧‍👦")
        driver.render()
        #expect(driver.plainLines()[0] == "a한👨‍👩‍👧‍👦")

        driver.handle(event: .key(.backspace))
        #expect(driver.store.value(of: name) == "a한")
        driver.handle(event: .key(.backspace))
        driver.handle(event: .key(.backspace))
        driver.handle(event: .key(.backspace))
        #expect(driver.store.value(of: name).isEmpty)
    }

    @Test func theFocusedFieldShowsAnInsertionPointAndTheFocusedButtonIsInverted() {
        var store = SlotStore()
        var (_, driver) = Self.form(&store)
        driver.render()
        #expect(!driver.cells[col: 0, row: 0].style.enabled.contains(.inverse))

        driver.handle(event: .key(.tab))
        driver.handle(event: .key(.character("x")))
        driver.render()
        #expect(driver.cells[col: 0, row: 0].grapheme == "x")
        #expect(driver.cells[col: 1, row: 0].style.enabled.contains(.inverse))

        driver.handle(event: .key(.tab))
        driver.render()
        #expect(!driver.cells[col: 1, row: 0].style.enabled.contains(.inverse))
        #expect(driver.cells[col: 0, row: 2].style.enabled.contains(.inverse))
    }

    @Test func enterSpaceAndClickStartAButtonAction() throws {
        var store = SlotStore()
        var (_, driver) = Self.form(&store)
        driver.render()
        driver.handle(event: .key(.tab))
        driver.handle(event: .key(.tab))
        driver.handle(event: .key(.enter))
        driver.handle(event: .key(.character(" ")))
        var actions = driver.takeTriggeredActions()
        #expect(actions.count == 2)
        #expect(actions.map(\.action.isExclusive) == [true, true])
        #expect(Set(actions.map(\.source)).count == 1)

        let cancel = try #require(driver.rect(ofID: "cancel"))
        #expect(cancel == CellRect(col: 0, row: 3, cols: 10, rows: 1))
        driver.handle(event: .mouse(TUIMouseEvent(kind: .press, position: CellPoint(col: 3, row: 3))))
        actions = driver.takeTriggeredActions()
        #expect(actions.count == 1)
        #expect(actions.first?.action.isExclusive == false)
        #expect(driver.focusedID == ItemKey("cancel"))
        #expect(driver.triggeredActions.isEmpty)
    }

    @Test func eventsNoControlTakesAreReported() {
        var store = SlotStore()
        var (_, driver) = Self.form(&store)
        driver.render()
        driver.handle(event: .key(.escape))
        driver.handle(event: .key(.character("q")))
        driver.handle(event: .mouse(TUIMouseEvent(kind: .press, position: CellPoint(col: 20, row: 3))))
        #expect(driver.unhandledEvents.count == 3)
        #expect(driver.unhandledEvents.first == .key(.escape))

        driver.handle(event: .resize(CellSize(cols: 40, rows: 10)))
        #expect(driver.size == CellSize(cols: 40, rows: 10))
    }

    @Test func aFocusSlotMirrorsFocusAndCanRequestIt() {
        var store = SlotStore()
        let first = store.makeSlot("")
        let second = store.makeSlot("")
        let secondFocused = store.makeSlot(false)
        var driver = TestDriver(store: store, cols: 20, rows: 2) {
            VStack {
                TextField("first", text: first.binding).id("first")
                TextField("second", text: second.binding).id("second").focused(secondFocused.binding)
            }
        }
        driver.render()
        driver.handle(event: .key(.tab))
        #expect(driver.focusedID == ItemKey("first"))
        #expect(!driver.store.value(of: secondFocused))

        driver.handle(event: .key(.tab))
        #expect(driver.store.value(of: secondFocused))

        driver.handle(event: .key(.tab))
        #expect(!driver.store.value(of: secondFocused))

        driver.store.set(secondFocused, to: true)
        driver.render()
        #expect(driver.focusedID == ItemKey("second"))
    }

    @Test func theDriverReadsTimeOnlyFromTheInjectedClock() {
        let clock = ManualClock()
        var driver = TUITestDriver(size: CellSize(cols: 4, rows: 1), clock: clock) {
            Text("hi")
        }
        driver.render()
        #expect(driver.lastPassDuration == .zero)
        #expect(clock.sleepCalls == 0)
    }
}
