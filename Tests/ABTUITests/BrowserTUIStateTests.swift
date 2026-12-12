import ABCore
import ABProtocol
import ABTUI
import Testing

/// What the daemon reports, applied to the pure state.
@Suite struct BrowserTUIStateTests {
    // MARK: - Tree

    @Test func aSnapshotBecomesRowsInDocumentOrder() {
        let rows = SemanticTree.rows(of: TUIFixtures.loginSnapshot())
        #expect(rows.map(\.id) == ["main|#0", "heading|Sign in#0", "@e1", "@e2", "@e3", "@e4", "@e5"])
        #expect(rows.map(\.depth) == [0, 1, 1, 1, 1, 1, 1])
        #expect(rows.map(\.activation) == [
            .inert, .inert, .edit(secure: false, multiline: false), .edit(secure: true, multiline: false), .click,
            .click, .click
        ])
        #expect(rows[1].label == "heading \"Sign in\" [level=1]")
        #expect(rows[2].label == "[e1] textbox \"Email\" = ada@example.test")
        #expect(rows[3].label == "[e2] textbox \"Password\"")
        #expect(rows[4].label == "[e3] checkbox \"Remember me\" [checked]")
        #expect(SemanticTree.focusable(rows).map(\.elementNumber) == [1, 2, 3, 4, 5])
    }

    @Test func rowsWithoutARefKeepDistinctIdentities() {
        let item = SnapshotNode(role: "listitem", name: "Item")
        let frame = SnapshotNode(role: "iframe", name: "Ad", ref: .frame(1))
        let snapshot = Snapshot(tab: "t1", url: "", title: "", generation: 1, nodes: [item, item, frame])
        let rows = SemanticTree.rows(of: snapshot)
        #expect(rows.map(\.id) == ["listitem|Item#0", "listitem|Item#1", "@f1"])
        #expect(rows[2].label == "[f1] iframe \"Ad\"")
        // A frame ref takes no input, so it takes no focus.
        #expect(rows[2].activation == .inert)
        #expect(SemanticTree.focusable(rows).isEmpty)
        #expect(SemanticTree.focusID(from: nil, offset: 1, in: rows) == nil)
    }

    @Test func focusMovesInsideTheListOfElements() {
        let rows = SemanticTree.rows(of: TUIFixtures.loginSnapshot())
        #expect(SemanticTree.focusID(from: nil, offset: 1, in: rows) == "@e1")
        #expect(SemanticTree.focusID(from: nil, offset: -1, in: rows) == "@e5")
        #expect(SemanticTree.focusID(from: "@e2", offset: 2, in: rows) == "@e4")
        #expect(SemanticTree.focusID(from: "@e2", offset: -9, in: rows) == "@e1")
        #expect(SemanticTree.focusID(from: "@e4", offset: 1_000_000, in: rows) == "@e5")
        #expect(SemanticTree.focusID(from: "gone", offset: 1, in: rows) == "@e1")
    }

    @Test func aNewSnapshotKeepsFocusOnlyWhileTheElementExists() {
        var state = TUIFixtures.state(.populated)
        state.focusedRowID = "@e5"
        var shorter = TUIFixtures.loginSnapshot()
        shorter.nodes[0].children.removeLast()
        shorter.generation = 4
        shorter.url = "https://shop.example/next"
        state.apply(snapshot: shorter)
        #expect(state.focusedRowID == nil)
        #expect(state.generation == 4)
        #expect(state.url == "https://shop.example/next")
        // The same page again: focus stays on an element that is still there. Another page drops it.
        state.focusedRowID = "@e4"
        var same = TUIFixtures.loginSnapshot()
        same.url = "https://shop.example/next"
        state.apply(snapshot: same)
        #expect(state.focusedRowID == "@e4")
    }

    @Test func anOpenInputClosesWhenItsElementOrTheLeaseIsGone() {
        var state = TUIFixtures.state(.humanControl)
        state.promptText = TUIFixtures.secret
        var other = TUIFixtures.loginSnapshot()
        other.nodes[0].children.remove(at: 2)
        state.apply(snapshot: other)
        #expect(state.prompt == .idle)
        #expect(state.promptText.isEmpty)

        var held = TUIFixtures.state(.humanControl)
        held.promptText = TUIFixtures.secret
        held.apply(control: ControlStatusResult(session: .default, state: .agentControl))
        #expect(held.prompt == .idle)
        #expect(held.promptText.isEmpty)
        #expect(held.banner == nil)
    }

    // MARK: - Events

    @Test func consoleAndNetworkEventsOnlyAddLines() {
        var state = TUIFixtures.state(.populated)
        var console = TUIFixtures.event(.consoleAdded, seq: 5)
        console.console = ConsoleEntry(level: .error, source: .exception, text: "boom\u{1B}[0m", timestampMs: 9)
        var network = TUIFixtures.event(.networkRecorded, seq: 6)
        var record = NetworkRecord(requestId: "7", url: "https://shop.example/api", method: "POST", timestampMs: 9)
        record.status = 503
        network.network = record
        #expect(state.apply(event: console).isEmpty)
        #expect(state.apply(event: network).isEmpty)
        #expect(state.consoleLog.last?.text == "[error] boom [0m")
        #expect(state.consoleLog.last?.tone == .failure)
        #expect(state.networkLog.last?.text == "POST 503 https://shop.example/api")
        #expect(state.networkLog.last?.tone == .failure)
        let ids = (state.actionLog + state.consoleLog + state.networkLog).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func controlEventsMoveTheLeaseAndAskForTheStatus() {
        var state = TUIFixtures.state(.populated)
        var requested = TUIFixtures.event(.controlRequested, seq: 2, text: "needs a person")
        requested.gate = GateInfo(kind: .auth, marker: "data-ab-gate")
        #expect(state.apply(event: requested) == .lease)
        #expect(state.lease.state == .handoffRequested)
        #expect(state.banner?.text == "human_required: auth gate · press t to take over")
        #expect(state.banner?.tone == .warning)

        #expect(state.apply(event: TUIFixtures.event(.controlTaken, seq: 3)) == .lease)
        #expect(state.lease.state == .humanControl)
        #expect(state.banner?.text == "another person controls this session")

        #expect(state.apply(event: TUIFixtures.event(.humanInput, seq: 4, text: "human clicked viewport")) == .page)
        #expect(state.actionLog.last?.text.hasSuffix("human clicked viewport") == true)
        #expect(state.actionLog.last?.tone == .human)

        var released = TUIFixtures.event(.controlReleased, seq: 5)
        released.urlChanged = true
        #expect(state.apply(event: released) == .everything)
        #expect(state.lease == TUILease())
        #expect(state.actionLog.last?.text.hasSuffix("control returned to the agent (url changed)") == true)
        #expect(state.banner == nil)
    }

    @Test func pageAndSessionEventsSayWhatToReadAgain() {
        var state = TUIFixtures.state(.populated)
        var navigated = TUIFixtures.event(.navigated, seq: 2)
        navigated.url = "https://shop.example/cart"
        #expect(state.apply(event: navigated) == .page)
        #expect(state.url == "https://shop.example/cart")
        #expect(state.actionLog.last?.text.hasSuffix("navigated t1 https://shop.example/cart") == true)
        #expect(state.apply(event: TUIFixtures.event(.tabOpened, seq: 3)) == .page)
        #expect(state.apply(event: TUIFixtures.event(.dialogOpened, seq: 4, text: "Leave?")) == .page)
        #expect(state.actionLog.last?.tone == .warning)

        var relaunched = TUIFixtures.event(.sessionRelaunched, seq: 5, text: "headed")
        relaunched.headless = false
        #expect(state.apply(event: relaunched) == .everything)
        #expect(state.headless == false)

        #expect(state.apply(event: TUIFixtures.event(.sessionClosed, seq: 6)).isEmpty)
        #expect(state.connection == .disconnected("the session was closed"))
        #expect(state.banner?.tone == .failure)
    }

    @Test func eventTimesUseTheLocalOffset() {
        #expect(TUIText.clock(0, utcOffsetSeconds: 0) == "00:00:00")
        #expect(TUIText.clock(1_700_000_001_000, utcOffsetSeconds: 0) == "22:13:21")
        #expect(TUIText.clock(1_700_000_001_000, utcOffsetSeconds: 9 * 3600) == "07:13:21")
        #expect(TUIText.clock(-1000, utcOffsetSeconds: 0) == "23:59:59")
        var state = TUIFixtures.state(.idle)
        state.utcOffsetSeconds = -5 * 3600
        _ = state.apply(event: TUIFixtures.event(.tabClosed, seq: 1))
        #expect(state.actionLog.last?.text == "17:13:21 tab closed t1")
    }

    @Test func logsKeepOnlyTheNewestLines() {
        var state = TUIFixtures.state(.idle)
        for index in 1...(BrowserTUIState.logCapacity + 50) {
            _ = state.apply(event: TUIFixtures.event(.actionCompleted, seq: UInt64(index), text: "page.click"))
        }
        #expect(state.actionLog.count == BrowserTUIState.logCapacity)
        #expect(state.actionLog.map(\.id) == Array(51...250).map(UInt64.init))
        var long = TUIFixtures.event(.actionCompleted, seq: 999, text: String(repeating: "x", count: 5000))
        long.tab = nil
        _ = state.apply(event: long)
        #expect(state.actionLog.last?.text.count == 240)
    }

    // MARK: - Failures and frames

    @Test func onlyALostDaemonOrSessionDisconnects() {
        var state = TUIFixtures.state(.populated)
        state.isBusy = true
        state.apply(failure: ABError(.staleRef, "@e9 is not on the current page"))
        #expect(state.connection == .connected)
        #expect(!state.isBusy)
        #expect(state.status == "stale_ref: @e9 is not on the current page")
        for code in [ErrorCode.daemonUnreachable, .sessionNotFound, .browserCrashed] {
            var lost = TUIFixtures.state(.populated)
            lost.apply(failure: ABError(code, "gone\nfor good"))
            #expect(lost.connection == .disconnected("gone for good"))
        }
    }

    @Test func aFrameIsKeptOnlyInThePixelMode() {
        var state = TUIFixtures.state(.populated)
        state.apply(screencast: TUIFixtures.screencast())
        #expect(state.pixel == nil)
        _ = state.admit(.setMode(.pixel))
        state.apply(screencast: TUIFixtures.screencast())
        #expect(state.pixel?.sequence == 1)
        state.apply(screencast: ScreencastResult(tab: .first, active: true, sequence: 0))
        // An answer without a frame keeps the last one on screen.
        #expect(state.pixel?.sequence == 1)
        state.apply(screencast: TUIFixtures.screencast(sequence: 4))
        #expect(state.pixel?.sequence == 4)
        #expect(state.admit(.setMode(.semantic)) == [.setMode(.semantic)])
        #expect(state.pixel == nil)
        #expect(state.admit(.setMode(.semantic)).isEmpty)
    }

    @Test func textFromAPageIsCleanedAndCut() {
        #expect(TUIText.sanitized("a\u{1B}[31mb\tc\r\nd\u{07}") == "a [31mb c  d ")
        #expect(TUIText.sanitized("한글 ✓") == "한글 ✓")
        #expect(TUIText.clipped("abcdef", to: 4) == "abc…")
        #expect(TUIText.clipped("abc", to: 4) == "abc")
        #expect(TUIText.clipped("abc", to: 0) == "abc")
        var state = TUIFixtures.state(.idle)
        state.apply(tabs: [TabInfo(id: .first, url: "https://a.example/\u{1B}c", title: "T\u{0}", active: true)])
        #expect(state.tabs.first?.url == "https://a.example/ c")
        #expect(state.url == "https://a.example/ c")
        #expect(state.title == "T ")
    }
}

/// A round of reads, applied as one change.
@Suite struct TUIReadingTests {
    @Test func aRoundOfReadsIsAppliedAndEndsTheBusyMark() {
        var state = TUIFixtures.state(.idle)
        state.connection = .connected
        state.isBusy = true
        var reading = TUIReading()
        var status = ControlStatusResult(session: .default, state: .agentControl)
        status.state = .humanControl
        status.held = true
        reading.control = status
        reading.tabs = TUIFixtures.tabs()
        reading.snapshot = TUIFixtures.loginSnapshot()
        reading.frame = TUIFixtures.screencast()
        state.apply(reading: reading)
        #expect(!state.isBusy)
        #expect(state.lease.isHeldHere)
        #expect(state.tabs.count == 2)
        #expect(state.rows.count == 7)
        // A frame is kept only in the pixel mode.
        #expect(state.pixel == nil)
        #expect(state.status.isEmpty)
    }

    @Test func aFailedReadKeepsWhatCameBeforeItAndSaysWhy() {
        var state = TUIFixtures.state(.populated)
        state.isBusy = true
        var reading = TUIReading()
        reading.tabs = [TabInfo(id: .first, url: "https://shop.example/gate", title: "Gate", active: true)]
        reading.failure = ABError(.humanRequired, "a person has to act first")
        state.apply(reading: reading)
        #expect(!state.isBusy)
        #expect(state.tabs.map(\.title) == ["Gate"])
        #expect(state.status == "human_required: a person has to act first")
        #expect(state.connection == .connected)
        // The tree that was read before stays on screen.
        #expect(state.rows.count == 7)
        state.apply(reading: TUIReading())
        #expect(state.status == "human_required: a person has to act first")
    }
}
