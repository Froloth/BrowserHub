import ABTUI
import Testing

/// A door for async code under test: while it is closed, everyone who passes waits. Tests use it to hold
/// a write or a shaping step at a known point without any timer. A cancelled task never waits, so a
/// test that goes wrong ends at its time limit.
actor Gate {
    private struct Parked {
        /// Entries to wait for, or nil to wait for the door to open.
        var entries: Int?
        var continuation: CheckedContinuation<Void, Never>
    }

    private var isOpen: Bool
    private var entries = 0
    private var parked: [Int: Parked] = [:]
    private var nextID = 0

    init(open: Bool = true) {
        isOpen = open
    }

    /// How many times `pass()` was entered.
    var entered: Int { entries }

    func close() {
        isOpen = false
    }

    func open() {
        isOpen = true
        release { $0.entries == nil }
    }

    func pass() async {
        entries += 1
        release { ($0.entries ?? .max) <= entries }
        if !isOpen { await park(untilEntries: nil) }
    }

    /// Returns when `pass()` was entered at least `count` times.
    func waitForEntries(_ count: Int) async {
        if entries < count { await park(untilEntries: count) }
    }

    private func park(untilEntries count: Int?) async {
        nextID += 1
        let id = nextID
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    parked[id] = Parked(entries: count, continuation: continuation)
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: Int) {
        parked.removeValue(forKey: id)?.continuation.resume()
    }

    private func release(where isDue: (Parked) -> Bool) {
        for (id, waiter) in parked where isDue(waiter) {
            parked[id] = nil
            waiter.continuation.resume()
        }
    }
}

/// A sink that keeps what it was given and can be held shut.
actor RecordingSink: TerminalOutputSink {
    let gate: Gate
    private(set) var frames: [ANSIFrame] = []

    init(gate: Gate = Gate()) {
        self.gate = gate
    }

    func write(_ frame: ANSIFrame) async {
        await gate.pass()
        frames.append(frame)
    }
}

/// Lets other tasks run until `condition` holds. Fails the test when it never does.
func eventually(
    _ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
) async {
    for _ in 0..<20_000 {
        if await condition() { return }
        await Task.yield()
    }
    Issue.record(what, sourceLocation: sourceLocation)
}

/// Gives every other task many chances to run, to show that none of them has anything to do.
func settle() async {
    for _ in 0..<2000 {
        await Task.yield()
    }
}

/// A field, an echo of what was typed, a counter and three buttons that add to it in different ways.
struct ConsoleScreen: TUIView {
    var text: SlotID<String>
    var count: SlotID<Int>
    var gate: Gate
    var clock: ManualClock

    var body: some TUIView {
        TextField("type", text: text.binding).id("field")
        SlotScope { slots in
            Text("echo \(slots[text])")
            Text("count \(slots[count])")
        }
        Button("once", exclusive: true) { [gate, count] context in
            await gate.pass()
            await context.update(count) { $0 += 1 }
        }
        .id("once")
        Button("each") { [gate, count] context in
            await gate.pass()
            await context.update(count) { $0 += 1 }
        }
        .id("each")
        Button("slow", timeout: .seconds(2)) { [clock, count] context in
            try await clock.sleep(for: .seconds(3600))
            await context.update(count) { $0 += 100 }
        }
        .id("slow")
    }
}

/// A console screen on a session with a manual clock, a recording sink and a gated text shaper.
struct ConsoleRig {
    let clock = ManualClock()
    let sinkGate = Gate()
    let shapeGate = Gate()
    let actionGate = Gate()
    let sink: RecordingSink
    let session: TUISessionActor<ManualClock>
    let text: SlotID<String>
    let count: SlotID<Int>

    init(cols: Int = 30, rows: Int = 6) {
        var store = SlotStore()
        text = store.makeSlot("")
        count = store.makeSlot(0)
        sink = RecordingSink(gate: sinkGate)
        let root = ConsoleScreen(text: text, count: count, gate: actionGate, clock: clock)
        let renderer = TUIRenderActor(root: root, sink: sink) { [shapeGate] request in
            await shapeGate.pass()
            return TextShaper.shape(request)
        }
        session = TUISessionActor(
            store: store, size: CellSize(cols: cols, rows: rows), renderer: renderer, clock: clock
        )
    }

    var lines: [String] {
        get async { await session.screen.plainLines() }
    }

    /// Starts the session and waits for the first frame, which is what tells it where the controls are.
    func start() async {
        await session.start()
        await session.waitUntilIdle()
    }

    /// Moves the focus to the control that is `tabs` Tab presses from the start.
    func focus(tabs: Int) async {
        await session.send(contentsOf: Array(repeating: .key(.tab), count: tabs))
        await session.waitUntilIdle()
    }
}
