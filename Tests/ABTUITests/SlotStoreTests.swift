import ABTUI
import Testing

@Suite struct SlotMaskTests {
    @Test func membersSurviveAcrossWordBoundaries() {
        let mask = SlotMask(slots: [3, 63, 64, 200])
        #expect(mask.indices == [3, 63, 64, 200])
        #expect(mask.count == 4)
        for index in [3, 63, 64, 200] {
            #expect(mask.contains(index))
        }
        for index in [0, 2, 4, 65, 199, 201, 4096] {
            #expect(!mask.contains(index))
        }
    }

    @Test func storesOnlyTheWordsBetweenLowestAndHighestMember() {
        let high = SlotMask(slot: 200)
        #expect(high.offset == 3)
        #expect(high.words.count == 1)

        var spread = SlotMask(slot: 130)
        spread.insert(5)
        #expect(spread.offset == 0)
        #expect(spread.words.count == 3)
        #expect(SlotMask().words.isEmpty)
    }

    @Test func equalMembersCompareEqualWhateverTheInsertionOrder() {
        var ascending = SlotMask()
        var descending = SlotMask()
        for index in [1, 70, 500] {
            ascending.insert(index)
        }
        for index in [500, 70, 1] {
            descending.insert(index)
        }
        #expect(ascending == descending)
        #expect(ascending == SlotMask(slot: 500).union(SlotMask(slots: [1, 70])))
    }

    @Test func intersectsOnlyWhenAMemberIsShared() {
        let low = SlotMask(slots: [1, 2, 3])
        let high = SlotMask(slots: [640, 641])
        let bridge = SlotMask(slots: [3, 640])
        #expect(!low.intersects(high))
        #expect(!high.intersects(low))
        #expect(low.intersects(bridge))
        #expect(high.intersects(bridge))
        #expect(!SlotMask().intersects(low))
        // Same word, different bits.
        #expect(!SlotMask(slot: 64).intersects(SlotMask(slot: 65)))
    }
}

@Suite struct SlotStoreTests {
    @Test func equalWriteIsDropped() {
        var store = SlotStore()
        let name = store.makeSlot("ada")
        #expect(store.generation == 0)

        let droppedWrite = store.set(name, to: "ada")
        #expect(!droppedWrite)
        #expect(store.generation == 0)
        #expect(store.dirty.isEmpty)

        let changedWrite = store.set(name, to: "grace")
        #expect(changedWrite)
        #expect(store.generation == 1)
        #expect(store.dirty == SlotMask(slot: name.index))
        #expect(store.value(of: name) == "grace")
    }

    @Test func generationOnlyGrowsAndCountsChanges() {
        var store = SlotStore()
        let counter = store.makeSlot(0)
        var seen: [UInt64] = []
        for value in [1, 1, 2, 2, 2, 3, 0, 0] {
            store.set(counter, to: value)
            seen.append(store.generation)
        }
        #expect(seen == [1, 1, 2, 2, 2, 3, 4, 4])
    }

    @Test func takeDirtyReturnsAndClearsTheChangeMask() {
        var store = SlotStore()
        let first = store.makeSlot(false)
        let second = store.makeSlot(0)
        store.set(first, to: true)
        store.update(second) { $0 += 1 }
        let taken = store.takeDirty()
        #expect(taken == SlotMask(slots: [first.index, second.index]))
        #expect(store.dirty.isEmpty)
    }

    @Test func dependencyTrackingRecordsExactlyTheSlotsRead() {
        var store = SlotStore()
        let first = store.makeSlot("a")
        let unread = store.makeSlot("b")
        let third = store.makeSlot(3)
        let tracked = store.withDependencyTracking { slots in
            slots[first] + String(slots.read(third.binding))
        }
        #expect(tracked.result == "a3")
        #expect(tracked.mask == SlotMask(slots: [first.index, third.index]))
        #expect(!tracked.mask.contains(unread.index))
    }

    @Test func aCopyIsAnIndependentSnapshot() {
        var store = SlotStore()
        let value = store.makeSlot(1)
        let snapshot = store
        store.set(value, to: 2)
        #expect(snapshot.value(of: value) == 1)
        #expect(snapshot.generation == 0)
    }
}

/// A view with a body of its own, to show that a body is evaluated once and not again.
private struct Labelled: TUIView {
    @Slot var value: SlotID<String>
    let title: String

    var body: some TUIView {
        HStack {
            Text(title)
            TextField("empty", text: $value)
        }
    }
}

@Suite struct SelectiveEvaluationTests {
    @Test func aWriteEvaluatesOnlyTheScopeThatReadTheSlot() {
        var store = SlotStore()
        let slots = (0..<3).map { store.makeSlot("row \($0)") }
        var driver = TestDriver(store: store, cols: 20, rows: 4) {
            VStack {
                ForEach(0..<3) { index in
                    SlotScope { reader in Text(reader[slots[index]]) }
                }
            }
        }
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 3)
        #expect(driver.plainLines() == ["row 0", "row 1", "row 2", ""])

        driver.store.set(slots[1], to: "changed")
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 1)
        #expect(driver.plainLines() == ["row 0", "changed", "row 2", ""])
    }

    @Test func anEqualWriteCausesNoWorkAndNoOutput() {
        var store = SlotStore()
        let slot = store.makeSlot("same")
        var driver = TestDriver(store: store, cols: 10, rows: 1) {
            SlotScope { reader in Text(reader[slot]) }
        }
        driver.render()
        let generation = driver.store.generation

        driver.store.set(slot, to: "same")
        let frame = driver.render()
        #expect(driver.store.generation == generation)
        #expect(driver.counters == PassCounters())
        #expect(frame.isEmpty)
    }

    @Test func nestedScopesAreEvaluatedIndependently() {
        var store = SlotStore()
        let outer = store.makeSlot("outer")
        let inner = store.makeSlot("inner")
        var driver = TestDriver(store: store, cols: 20, rows: 2) {
            SlotScope { reader in
                VStack {
                    Text(reader[outer])
                    SlotScope { nested in Text(nested[inner]) }
                }
            }
        }
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 2)

        driver.store.set(inner, to: "INNER")
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 1)
        #expect(driver.plainLines() == ["outer", "INNER"])

        driver.store.set(outer, to: "OUTER")
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 2)
        #expect(driver.plainLines() == ["OUTER", "INNER"])
    }

    @Test func aViewBodyIsEvaluatedOnceAndABoundControlReadsItsOwnSlot() {
        var store = SlotStore()
        let name = store.makeSlot("")
        let mail = store.makeSlot("")
        var driver = TestDriver(store: store, cols: 24, rows: 2) {
            VStack {
                Labelled(value: name, title: "Name")
                Labelled(value: mail, title: "Mail")
            }
        }
        driver.render()
        // Two bodies and the two text fields inside them.
        #expect(driver.counters.evaluatedSubtrees == 4)

        driver.store.set(mail, to: "a@b.test")
        driver.render()
        #expect(driver.counters.evaluatedSubtrees == 1)
        #expect(driver.plainLines() == ["Name empty", "Mail a@b.test"])
    }
}
