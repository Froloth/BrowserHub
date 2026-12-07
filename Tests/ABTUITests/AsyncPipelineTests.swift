import ABTUI
import Testing

private struct ThreeLines: TUIView {
    var slots: [SlotID<String>]

    var body: some TUIView {
        ForEach(slots, id: \.index) { slot in
            SlotScope { Text($0[slot]) }
        }
    }
}

@Suite("Off-thread render pipeline", .timeLimit(.minutes(1)))
struct AsyncPipelineTests {
    @Test("generations that arrive during a write are skipped and one pass renders the newest")
    func latestWins() async throws {
        var store = SlotStore()
        let slots = ["a0", "b0", "c0"].map { store.makeSlot($0) }
        let sink = RecordingSink(gate: Gate(open: false))
        let renderer = TUIRenderActor(root: ThreeLines(slots: slots), sink: sink)
        let size = CellSize(cols: 10, rows: 3)
        var frames = renderer.feedback.makeAsyncIterator()

        await renderer.submit(RenderRequest(
            generation: 0, input: RenderInput(store: store, dirty: store.takeDirty(), size: size)
        ))
        // Frame 0 is being written. Three more states arrive, each changing another line.
        await sink.gate.waitForEntries(1)
        for (generation, value) in ["a1", "b2", "c3"].enumerated() {
            store.set(slots[generation], to: value)
            await renderer.submit(RenderRequest(
                generation: UInt64(generation + 1),
                input: RenderInput(store: store, dirty: store.takeDirty(), size: size)
            ))
        }
        let during = await renderer.statistics
        #expect(during.submitted == 4)
        #expect(during.passes == 1)
        #expect(during.skipped == 2)

        await sink.gate.open()
        let first = try #require(await frames.next())
        let second = try #require(await frames.next())
        #expect(first.generation == 0)
        #expect(first.buffer.plainLines() == ["a0", "b0", "c0"])
        // Generations 1 and 2 were never rendered, but what they changed is in the frame of 3.
        #expect(second.generation == 3)
        #expect(second.buffer.plainLines() == ["a1", "b2", "c3"])
        #expect(second.counters.evaluatedSubtrees == 3)
        let after = await renderer.statistics
        #expect(after.passes == 2)
        #expect(after.framesWritten == 2)
        #expect(after.skipped == 2)
        #expect(await sink.frames.count == 2)
        await renderer.shutdown()
    }

    @Test("a request that overtakes a newer one does not replace it")
    func generationsDecideOrder() async throws {
        var store = SlotStore()
        let slots = [store.makeSlot("old")]
        let sink = RecordingSink(gate: Gate(open: false))
        let renderer = TUIRenderActor(root: ThreeLines(slots: slots), sink: sink)
        let size = CellSize(cols: 10, rows: 1)
        var frames = renderer.feedback.makeAsyncIterator()
        let stale = RenderInput(store: store, dirty: store.takeDirty(), size: size)
        await renderer.submit(RenderRequest(generation: 0, input: stale))
        await sink.gate.waitForEntries(1)
        var newest = store
        newest.set(slots[0], to: "new")
        let dirty = newest.takeDirty()
        await renderer.submit(RenderRequest(generation: 7, input: RenderInput(store: newest, dirty: dirty, size: size)))
        await renderer.submit(RenderRequest(generation: 5, input: stale))
        await sink.gate.open()
        _ = await frames.next()
        let second = try #require(await frames.next())
        #expect(second.generation == 7)
        #expect(second.buffer.plainLines() == ["new"])
        await renderer.shutdown()
    }

    @Test("texts are shaped on child tasks ahead of the pass, which then shapes nothing")
    func shapesAhead() async throws {
        var store = SlotStore()
        let slots = (0..<40).map { store.makeSlot("row \($0) " + String(repeating: "word ", count: $0)) }
        let renderer = TUIRenderActor(root: ThreeLines(slots: slots), sink: RecordingSink())
        var frames = renderer.feedback.makeAsyncIterator()
        let input = RenderInput(store: store, dirty: store.takeDirty(), size: CellSize(cols: 24, rows: 200))
        await renderer.submit(RenderRequest(generation: 1, input: input))
        let frame = try #require(await frames.next())
        #expect(frame.counters.shapedTexts == 0)
        #expect(await renderer.statistics.textsShapedAhead == 40)

        var reference = RenderPipeline(root: ThreeLines(slots: slots))
        let direct = reference.render(input)
        #expect(direct.counters.shapedTexts == 40)
        #expect(frame.buffer == direct.buffer)
        await renderer.shutdown()
    }

    @Test("slow shaping and a slow terminal do not hold up input, and the backlog becomes one frame")
    func inputIsNotBlocked() async {
        let rig = ConsoleRig()
        await rig.start()
        await rig.focus(tabs: 1)
        let before = await rig.session.renderer.statistics
        let flushesBefore = await rig.session.statistics.flushes

        // The pass for "h" stops in the shaper.
        await rig.shapeGate.close()
        let entered = await rig.shapeGate.entered
        await rig.session.send(.key(.character("h")))
        await rig.shapeGate.waitForEntries(entered + 1)
        // Input keeps going: each call returns while the render actor is stuck. Every call is followed
        // by its own flush here, so the count below does not depend on scheduling.
        await rig.session.send(contentsOf: "ell".map { .key(.character($0)) })
        await eventually("the batch was flushed") { await rig.session.statistics.flushes == flushesBefore + 2 }
        for (offset, character) in "o!!".enumerated() {
            await rig.session.send(.key(.character(character)))
            await eventually("the key was flushed") {
                await rig.session.statistics.flushes == flushesBefore + 3 + offset
            }
        }
        #expect(await rig.session.snapshot().value(of: rig.text) == "hello!!")
        #expect(await rig.session.renderer.statistics.passes == before.passes)
        #expect(await rig.lines.contains("echo"))
        let flushes = await rig.session.statistics.flushes - flushesBefore
        // One flush for "h", one for the batch "ell" and one for each later key.
        #expect(flushes == 5)

        await rig.shapeGate.open()
        await rig.session.waitUntilIdle()
        let after = await rig.session.renderer.statistics
        #expect(after.passes == before.passes + 2)
        #expect(after.skipped == before.skipped + flushes - 2)
        #expect(await rig.lines.contains("echo hello!!"))
        await rig.session.shutdown()
    }

    @Test("an exclusive action ignores taps while it runs; a plain action runs once per tap")
    func exclusiveActions() async {
        let rig = ConsoleRig()
        await rig.start()
        await rig.actionGate.close()
        await rig.focus(tabs: 2)
        await rig.session.send(contentsOf: [.key(.enter), .key(.enter), .key(.character(" "))])
        var statistics = await rig.session.actionStatistics
        #expect(statistics.started == 1)
        #expect(statistics.dropped == 2)

        await rig.actionGate.open()
        await rig.session.waitForActions()
        await rig.session.waitUntilIdle()
        #expect(await rig.lines.contains("count 1"))
        // The run is over, so the control accepts a tap again.
        await rig.session.send(.key(.enter))
        await rig.session.waitForActions()
        #expect(await rig.session.snapshot().value(of: rig.count) == 2)

        await rig.actionGate.close()
        await rig.focus(tabs: 1)
        await rig.session.send(contentsOf: [.key(.enter), .key(.enter), .key(.enter)])
        statistics = await rig.session.actionStatistics
        #expect(statistics.started == 5)
        #expect(statistics.dropped == 2)
        await rig.actionGate.open()
        await rig.session.waitForActions()
        #expect(await rig.session.snapshot().value(of: rig.count) == 5)
        #expect(await rig.session.actionStatistics.completed == 5)
        await rig.session.shutdown()
    }

    @Test("an action that outlives its deadline is cancelled and reported as timed out")
    func actionDeadline() async {
        let rig = ConsoleRig()
        await rig.start()
        await rig.focus(tabs: 4)
        await rig.session.send(.key(.enter))
        // The body sleeps and the deadline sleeps, both on the manual clock.
        await eventually("the action and its deadline are waiting") { rig.clock.pendingSleepers == 2 }
        rig.clock.advance(by: .seconds(1))
        await settle()
        #expect(await rig.session.actionStatistics.timedOut == 0)
        rig.clock.advance(by: .seconds(1))
        await rig.session.waitForActions()
        let statistics = await rig.session.actionStatistics
        #expect(statistics.timedOut == 1)
        #expect(statistics.completed == 0)
        #expect(rig.clock.pendingSleepers == 0)
        #expect(await rig.session.snapshot().value(of: rig.count) == 0)
        await rig.session.shutdown()
    }

    @Test("teardown cancels running actions and sources and waits for them")
    func teardownCancels() async {
        let rig = ConsoleRig()
        await rig.start()
        await rig.actionGate.close()
        let (stream, feed) = AsyncStream.makeStream(of: String.self)
        await rig.session.attach(Source(stream, into: rig.text))
        await rig.focus(tabs: 4)
        await rig.session.send(.key(.enter))
        await eventually("the slow action is waiting") { rig.clock.pendingSleepers == 2 }

        await rig.session.shutdown()
        let statistics = await rig.session.actionStatistics
        #expect(statistics.started == 1)
        #expect(statistics.cancelled == 1)
        #expect(statistics.completed == 0)
        #expect(rig.clock.pendingSleepers == 0)
        // Nothing reaches a session that was torn down.
        feed.yield("late")
        await rig.session.send(.key(.character("x")))
        await settle()
        #expect(await rig.session.snapshot().value(of: rig.text).isEmpty)
        #expect(await rig.session.snapshot().value(of: rig.count) == 0)
    }

    @Test("an idle screen runs nothing: no timer, no flush, no pass until a source speaks")
    func idleCostsNothing() async {
        let rig = ConsoleRig()
        let (stream, feed) = AsyncStream.makeStream(of: String.self)
        await rig.session.attach(Source(stream, into: rig.text))
        await rig.session.start()
        await rig.session.waitUntilIdle()
        let session = await rig.session.statistics
        let renderer = await rig.session.renderer.statistics
        let written = await rig.sink.frames.count

        await settle()
        // An event no control takes and a write that changes nothing ask for no frame either.
        await rig.session.send(.key(.character("q")))
        await rig.session.transact { [text = rig.text] in $0.set(text, to: "") }
        await settle()
        #expect(await rig.session.statistics.flushes == session.flushes)
        #expect(await rig.session.renderer.statistics == renderer)
        #expect(await rig.sink.frames.count == written)
        #expect(rig.clock.sleepCalls == 0)

        feed.yield("token")
        await eventually("the source value reached the store") {
            await rig.session.snapshot().value(of: rig.text) == "token"
        }
        await rig.session.waitUntilIdle()
        #expect(await rig.lines.contains("echo token"))
        #expect(await rig.session.statistics.flushes == session.flushes + 1)
        #expect(await rig.session.renderer.statistics.passes == renderer.passes + 1)
        #expect(await rig.sink.frames.count == written + 1)
        #expect(rig.clock.sleepCalls == 0)
        await rig.session.shutdown()
    }
}
