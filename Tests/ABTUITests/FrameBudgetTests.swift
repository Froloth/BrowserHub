import ABCore
import ABProtocol
import ABTUI
import Synchronization
import TerminalUI
import Testing

/// A sink that can hold frames back, as a slow terminal does.
actor GatedSink: TerminalOutputSink {
    private(set) var frames = 0
    private var isOpen = true
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func writeFrame(_: [UInt8]) async {
        if !isOpen {
            await withCheckedContinuation { waiters.append($0) }
        }
        frames += 1
    }

    func close() {
        isOpen = false
    }

    func open() {
        isOpen = true
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }
}

/// What the TUI costs per frame: nothing at rest, little for a change of one member, and never more
/// frames on the wire than the terminal can take.
@Suite struct FrameBudgetTests {
    struct Cost: Sendable, Equatable {
        var profile: FrameProfile
        var rendered: Int
        var written: Int
    }

    /// Applies `change` to a settled scene and returns the last frame's profile with the frames it took.
    static func cost(
        of change: @Sendable (ObservableStore<BrowserTUIState>) -> Void, in scene: TUIScene
    ) async -> Cost {
        let before = await scene.renderer.statistics
        change(scene.store)
        await scene.renderer.settle()
        let after = await scene.renderer.statistics
        return Cost(
            profile: await scene.renderer.profile, rendered: after.renderedFrames - before.renderedFrames,
            written: after.writtenFrames - before.writtenFrames)
    }

    // MARK: - At rest

    @Test(arguments: TUIScenario.allCases)
    func aSceneAtRestRendersNothing(_ scenario: TUIScenario) async throws {
        let scene = await TUIScene.start(scenario, size: TUIFixtures.sizes[0])
        let settled = await scene.renderer.statistics
        let generation = await scene.renderer.profile.generation
        try await Task.sleep(for: .milliseconds(40))
        await scene.renderer.settle()
        let rested = await scene.renderer.statistics
        let written = await scene.renderer.writtenFrames.count
        let restedGeneration = await scene.renderer.profile.generation
        await scene.renderer.shutdown()
        #expect(rested == settled)
        #expect(restedGeneration == generation)
        #expect(written == settled.writtenFrames)
        #expect(settled.failedWrites == 0)
    }

    @Test func aWatchThatWaitsForEventsWakesNothing() async throws {
        let (events, feed) = AsyncStream.makeStream(of: SessionEvent.self)
        let store = ObservableStore(TUIFixtures.state(.populated))
        let driver = BrowserTUIDriver(dispatch: { _ in }, watch: {
            for await event in events { store.commit { _ = $0.apply(event: event) } }
        })
        let view = BrowserTUIView(store: store, driver: driver)
        let renderer = await TestRenderer.start(view, size: TUIFixtures.sizes[0])
        let settled = await renderer.statistics
        try await Task.sleep(for: .milliseconds(40))
        #expect(await renderer.statistics == settled)

        // One event wakes the scene once; then it rests again.
        feed.yield(TUIFixtures.event(.actionCompleted, seq: 9, text: "page.fill"))
        while store.state.actionLog.count < 2 { await Task.yield() }
        await renderer.settle()
        let woken = await renderer.statistics
        try await Task.sleep(for: .milliseconds(40))
        let rested = await renderer.statistics
        feed.finish()
        await renderer.shutdown()
        #expect(woken.renderedFrames == settled.renderedFrames + 1)
        #expect(rested == woken)
    }

    @Test func aCommitThatChangesNothingRendersNothing() async {
        let scene = await TUIScene.start(.populated, size: TUIFixtures.sizes[0])
        let unchanged: [@Sendable (ObservableStore<BrowserTUIState>) -> Void] = [
            { $0.commit { _ in } },
            { $0.commit { $0.apply(snapshot: TUIFixtures.loginSnapshot()) } },
            { $0.commit { $0.apply(tabs: TUIFixtures.tabs()) } },
            { $0.commit { $0.apply(control: ControlStatusResult(session: .default, state: .agentControl)) } },
            { $0.commit { $0.apply(screencast: TUIFixtures.screencast()) } },
            { $0.commit { $0.isBusy = false } }
        ]
        for change in unchanged {
            let cost = await Self.cost(of: change, in: scene)
            #expect(cost.rendered == 0)
            #expect(cost.written == 0)
        }
        await scene.renderer.shutdown()
    }

    // MARK: - One member

    @Test(arguments: TUIFixtures.sizes)
    func aStatusLineCostsOneBodyAndOneRow(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.populated, size: size)
        let cost = await Self.cost(of: { $0.commit { $0.status = "clicked @e4" } }, in: scene)
        await scene.renderer.shutdown()
        #expect(cost.rendered == 1 && cost.written == 1)
        #expect(cost.profile.evaluatedBodies <= 2)
        #expect(cost.profile.resolvedNodes <= 8)
        #expect(cost.profile.shapedTexts <= 2)
        #expect(cost.profile.dirtyCells <= size.width)
        #expect(cost.profile.passes == 1)
    }

    @Test(arguments: TUIFixtures.sizes)
    func aLogLineCostsOnePane(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.populated, size: size)
        let cost = await Self.cost(
            of: { $0.commit { _ = $0.apply(event: TUIFixtures.event(.actionCompleted, seq: 7, text: "page.fill")) } },
            in: scene)
        await scene.renderer.shutdown()
        #expect(cost.rendered == 1 && cost.written == 1)
        #expect(cost.profile.evaluatedBodies <= 2)
        #expect(cost.profile.resolvedNodes <= 24)
        #expect(cost.profile.shapedTexts <= 2)
        // One new line inside a log pane, which is at most 44 columns wide.
        #expect(cost.profile.dirtyCells <= 44)
    }

    @Test(arguments: TUIFixtures.sizes)
    func theBusyMarkCostsOneCell(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.populated, size: size)
        let cost = await Self.cost(of: { $0.commit { $0.isBusy = true } }, in: scene)
        await scene.renderer.shutdown()
        #expect(cost.rendered == 1 && cost.written == 1)
        #expect(cost.profile.evaluatedBodies <= 2)
        #expect(cost.profile.resolvedNodes <= 4)
        #expect(cost.profile.dirtyCells == 1)
    }

    @Test(arguments: TUIFixtures.sizes)
    func aFocusStepRepaintsTwoRows(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.populated, size: size)
        await scene.renderer.press(.downArrow)
        let before = await scene.renderer.statistics
        await scene.renderer.press(.downArrow)
        let after = await scene.renderer.statistics
        let profile = await scene.renderer.profile
        await scene.renderer.shutdown()
        // The step itself and the scroll that keeps the row in view.
        #expect(after.renderedFrames - before.renderedFrames <= 2)
        #expect(after.writtenFrames - before.writtenFrames <= 2)
        // The marker and the emphasis move from one row to the next; nothing else changes.
        #expect(profile.dirtyCells <= 2 * (size.width - MainPanesWidth.logs(in: size.width)))
        #expect(profile.resolvedNodes <= 40)
    }

    @Test func aNewFrameOfThePageCostsOnePane() async {
        let scene = await TUIScene.start(.pixel, size: TUIFixtures.sizes[0])
        let cost = await Self.cost(
            of: { $0.commit { $0.apply(screencast: TUIFixtures.screencast(sequence: 2)) } }, in: scene)
        await scene.renderer.shutdown()
        #expect(cost.rendered == 1 && cost.written == 1)
        #expect(cost.profile.evaluatedBodies <= 3)
        #expect(cost.profile.resolvedNodes <= 12)
        // The picture is drawn by the terminal: no cell of the grid changes.
        #expect(cost.profile.dirtyCells == 0)
    }

    @Test func oneMemberCostsFarLessThanTheWholeState() async {
        let scene = await TUIScene.start(.populated, size: TUIFixtures.sizes[0])
        let first = await scene.renderer.profile
        let member = await Self.cost(of: { $0.commit { $0.status = "one" } }, in: scene)
        let whole = await Self.cost(of: { $0.update { $0.status = "two" } }, in: scene)
        await scene.renderer.shutdown()
        #expect(first.evaluatedBodies >= 20)
        #expect(whole.profile.evaluatedBodies >= 20)
        #expect(member.profile.evaluatedBodies * 10 <= whole.profile.evaluatedBodies)
        #expect(member.profile.resolvedNodes * 10 <= whole.profile.resolvedNodes)
    }

    // MARK: - Bursts

    @Test func aBurstOfEventsNeverRendersMoreThanOneFramePerEvent() async {
        let scene = await TUIScene.start(.populated, size: TUIFixtures.sizes[0])
        let burst = 300
        let cost = await Self.cost(
            of: { store in
                for index in 0..<burst {
                    let event = TUIFixtures.event(.actionCompleted, seq: UInt64(100 + index), text: "page.click")
                    store.commit { _ = $0.apply(event: event) }
                }
            }, in: scene)
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(cost.rendered >= 1 && cost.rendered <= burst)
        #expect(cost.written <= cost.rendered)
        #expect(scene.store.state.actionLog.count == BrowserTUIState.logCapacity)
        // The pane follows its newest line.
        #expect(text.contains(TUIText.clock(1_700_000_399_000, utcOffsetSeconds: 0) + " agent click t1"))
    }

    @Test func aSlowTerminalGetsOnlyTheNewestFrame() async {
        let sink = GatedSink()
        let store = ObservableStore(TUIFixtures.state(.populated))
        let renderer = await TestRenderer.start(
            BrowserTUIView(store: store), size: TUIFixtures.sizes[0], output: sink)
        let settled = await renderer.statistics
        let writtenBefore = await sink.frames
        await sink.close()
        let burst = 60
        for index in 0..<burst {
            await renderer.sendWithoutSettling([.key(KeyPress(key: index.isMultiple(of: 2) ? .downArrow : .upArrow))])
        }
        await renderer.sendWithoutSettling([.key(KeyPress(key: .end))])
        let held = await renderer.statistics
        await sink.open()
        await renderer.settle()
        let done = await renderer.statistics
        let written = await sink.frames - writtenBefore
        let text = await renderer.text
        await renderer.shutdown()
        #expect(held.renderedFrames - settled.renderedFrames >= burst)
        #expect(held.writtenFrames == settled.writtenFrames)
        // Every frame painted while the terminal was busy replaced the one waiting before it.
        #expect(done.coalescedFrames - settled.coalescedFrames >= burst - 2)
        #expect(written <= 3)
        #expect(done.failedWrites == 0)
        #expect(text.contains("▸   [e5] link \"Forgot password?\""))
    }
}

/// The width of the log column, as `MainPanes` computes it.
enum MainPanesWidth {
    static func logs(in width: Int) -> Int {
        min(44, max(24, width * 2 / 5))
    }
}
