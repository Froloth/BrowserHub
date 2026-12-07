public struct SessionStatistics: Sendable, Equatable {
    /// Events routed.
    public var events = 0
    /// States handed to the render actor.
    public var flushes = 0
    /// Frames whose feedback came back.
    public var frames = 0

    public init() {}
}

/// Owns the state of one screen: the slot store, focus, input routing, running actions and sources.
///
/// Nothing here waits for rendering. An event changes the store and returns; the changed state is handed
/// to the render actor by one coalesced flush, however many events arrived before it ran. The session
/// sets no timer and polls nothing: with no event, no source value and no running action, no task of
/// the session is scheduled.
public actor TUISessionActor<ClockType: Clock> where ClockType.Duration == Duration {
    nonisolated public let renderer: TUIRenderActor
    /// Events no control took, for the application's own key bindings. Only the newest are kept.
    nonisolated public let unhandledEvents: AsyncStream<TUIEvent>

    public private(set) var statistics = SessionStatistics()
    /// The cells of the last frame the terminal received.
    public private(set) var screen = CellBuffer(size: .zero)

    private let clock: ClockType
    private let unhandled: AsyncStream<TUIEvent>.Continuation
    private var store: SlotStore
    private var size: CellSize
    private var router = InputRouter()
    private var interaction = InteractionMap()
    private var scrolls: [ScrollCommand] = []
    private var actions = ActionTable()
    private var sources: [UInt64: Task<Void, Never>] = [:]
    private var nextSourceID: UInt64 = 0
    private var feedbackTask: Task<Void, Never>?
    /// Generation of the last state handed to the render actor, and of the last frame that came back.
    private var generation: UInt64 = 0
    private var renderedGeneration: UInt64 = 0
    private var isFlushScheduled = false
    private var isStopped = false
    private var waiters: [UInt64: Waiter] = [:]
    private var nextWaiterID: UInt64 = 0

    private enum Wait {
        case idle
        case actions
    }

    private struct Waiter {
        var kind: Wait
        var continuation: CheckedContinuation<Void, Never>
    }

    private static var unhandledBacklog: Int { 64 }

    public init(store: SlotStore = SlotStore(), size: CellSize, renderer: TUIRenderActor, clock: ClockType) {
        self.store = store
        self.size = size
        self.renderer = renderer
        self.clock = clock
        (unhandledEvents, unhandled) = AsyncStream.makeStream(
            of: TUIEvent.self, bufferingPolicy: .bufferingNewest(Self.unhandledBacklog)
        )
    }

    public var actionStatistics: ActionStatistics { actions.statistics }
    public var focus: Int? { router.focus }

    /// Starts listening to the render actor and renders the first frame. Calling it again does nothing.
    public func start() {
        guard feedbackTask == nil, !isStopped else { return }
        let frames = renderer.feedback
        feedbackTask = Task { [weak self] in
            for await feedback in frames {
                await self?.absorb(feedback)
            }
        }
        scheduleFlush()
    }

    /// Routes one input event. Returns without waiting for a frame or for an action it started.
    public func send(_ event: TUIEvent) {
        send(contentsOf: [event])
    }

    /// Routes several events, for example everything one read from the terminal held, and asks for at
    /// most one frame.
    public func send(contentsOf events: [TUIEvent]) {
        guard !isStopped else { return }
        let focused = router.focus
        var needsFrame = false
        for event in events {
            statistics.events += 1
            needsFrame = route(event) || needsFrame
        }
        if needsFrame || router.focus != focused || !store.dirty.isEmpty { scheduleFlush() }
    }

    /// Applies writes to the store as one step: no frame shows a state between them.
    public func transact(_ body: ActionContext.Mutation) {
        guard !isStopped else { return }
        body(&store)
        if !store.dirty.isEmpty { scheduleFlush() }
    }

    public func snapshot() -> SlotStore {
        store
    }

    /// Feeds the values of `source` into the store until the stream ends or the session shuts down.
    public func attach<Element>(_ source: Source<Element>) {
        guard !isStopped else { return }
        nextSourceID += 1
        let id = nextSourceID
        sources[id] = Task { [weak self] in
            for await element in source.stream {
                await self?.transact { store in
                    source.apply(element, &store)
                }
            }
            await self?.sourceEnded(id)
        }
    }

    /// Returns when the terminal shows the current state: no flush is waiting and the frame of the last
    /// flush came back. Also returns when the session shuts down or the calling task is cancelled.
    public func waitUntilIdle() async {
        if isIdle { return }
        await park(.idle)
    }

    /// Returns when no action is running, the session shuts down or the calling task is cancelled.
    public func waitForActions() async {
        if actions.isEmpty { return }
        await park(.actions)
    }

    /// Tears the screen down: cancels running actions and sources, waits for them to end and stops the
    /// render actor.
    public func shutdown() async {
        guard !isStopped else { return }
        isStopped = true
        let running = Array(actions.tasks.values) + Array(sources.values)
        for task in running {
            task.cancel()
        }
        for task in running {
            await task.value
        }
        await renderer.shutdown()
        await feedbackTask?.value
        feedbackTask = nil
        unhandled.finish()
        resume(.idle)
        resume(.actions)
    }

    /// Returns true when the event changed something only a new frame can show.
    private func route(_ event: TUIEvent) -> Bool {
        var needsFrame = false
        for effect in router.handle(event, map: interaction, store: &store) {
            switch effect {
            case .action(let invocation):
                run(invocation)
            case .resize(let newSize):
                needsFrame = needsFrame || newSize != size
                size = newSize
            case .scroll(let command):
                scrolls.append(command)
                needsFrame = true
            case .unhandled(let event):
                unhandled.yield(event)
            }
        }
        return needsFrame
    }

    private var isIdle: Bool {
        isStopped || (!isFlushScheduled && renderedGeneration == generation)
    }

    private func scheduleFlush() {
        guard !isFlushScheduled, !isStopped, feedbackTask != nil else { return }
        isFlushScheduled = true
        Task { [weak self] in
            await self?.flush()
        }
    }

    private func flush() async {
        isFlushScheduled = false
        guard !isStopped else { return }
        generation += 1
        statistics.flushes += 1
        var input = RenderInput(store: store, dirty: store.takeDirty(), size: size, focus: router.focus)
        input.scrolls = scrolls
        scrolls = []
        await renderer.submit(RenderRequest(generation: generation, input: input))
    }

    private func absorb(_ feedback: RenderFeedback) {
        statistics.frames += 1
        renderedGeneration = max(renderedGeneration, feedback.generation)
        interaction = feedback.interaction
        screen = feedback.buffer
        for write in feedback.geometry {
            store.absorb(write.slot, write.rect)
        }
        // A control that left the screen loses focus, and `.focused` slots follow. Both may change the
        // store and so ask for another frame.
        router.reconcile(map: interaction, store: &store)
        if !store.dirty.isEmpty { scheduleFlush() }
        if isIdle { resume(.idle) }
    }

    private func run(_ invocation: ActionInvocation) {
        guard let id = actions.admit(invocation) else { return }
        let context = ActionContext(
            transact: { [weak self] body in await self?.transact(body) },
            snapshot: { [weak self] in await self?.snapshot() ?? SlotStore() }
        )
        let task = Task { [weak self, clock] in
            let outcome = await ActionRun.outcome(of: invocation.action, context: context, clock: clock)
            await self?.finish(id, invocation, outcome)
        }
        actions.track(task, as: id)
    }

    private func finish(_ id: UInt64, _ invocation: ActionInvocation, _ outcome: ActionOutcome) {
        actions.finish(id, invocation, outcome)
        if actions.isEmpty { resume(.actions) }
    }

    private func sourceEnded(_ id: UInt64) {
        sources[id] = nil
    }

    private func park(_ kind: Wait) async {
        nextWaiterID += 1
        let id = nextWaiterID
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[id] = Waiter(kind: kind, continuation: continuation)
                }
            }
        } onCancel: {
            Task { await self.unpark(id) }
        }
    }

    private func unpark(_ id: UInt64) {
        waiters.removeValue(forKey: id)?.continuation.resume()
    }

    private func resume(_ kind: Wait) {
        for (id, waiter) in waiters where waiter.kind == kind {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }
}
