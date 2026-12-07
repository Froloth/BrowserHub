internal import ABCore

/// How one run of an action ended.
public enum ActionOutcome: Sendable, Equatable {
    case completed
    /// The body threw. The text describes the error.
    case failed(String)
    /// The run took longer than the action's `timeout` and was cancelled.
    case timedOut
    /// The screen was torn down while the action ran.
    case cancelled
}

/// Counts of the actions a session ran. Counters, not a log, so a long session does not grow.
public struct ActionStatistics: Sendable, Equatable {
    public var started = 0
    /// Triggers ignored because an exclusive action from the same control was still running.
    public var dropped = 0
    public var completed = 0
    public var failed = 0
    public var timedOut = 0
    public var cancelled = 0
    public var lastFailure: String?

    public init() {}

    mutating func record(_ outcome: ActionOutcome) {
        switch outcome {
        case .completed: completed += 1
        case .timedOut: timedOut += 1
        case .cancelled: cancelled += 1
        case .failed(let reason):
            failed += 1
            lastFailure = reason
        }
    }
}

/// Runs action bodies. The only place of a screen where `await` happens on behalf of a view.
enum ActionRun {
    /// Runs `action` to its end, to its deadline or to the cancellation of the calling task.
    ///
    /// A deadline cancels the body and waits for it to return: an action that ignores cancellation
    /// keeps its task until it finishes on its own.
    static func outcome<ClockType: Clock>(
        of action: TUIAction, context: ActionContext, clock: ClockType
    ) async -> ActionOutcome where ClockType.Duration == Duration {
        do {
            if let timeout = action.timeout {
                let body = action.body
                try await withDeadline(timeout, clock: clock, what: "action") {
                    try await body(context)
                }
            } else {
                try await action.body(context)
            }
            return .completed
        } catch let error as ABError where error.code == .timeout {
            return Task.isCancelled ? .cancelled : .timedOut
        } catch {
            return Task.isCancelled || error is CancellationError ? .cancelled : .failed(String(describing: error))
        }
    }
}

/// The actions of a session that are running.
struct ActionTable {
    private(set) var tasks: [UInt64: Task<Void, Never>] = [:]
    /// Controls with an exclusive action in flight.
    private var exclusive: Set<Int> = []
    private var nextID: UInt64 = 0
    var statistics = ActionStatistics()

    var isEmpty: Bool { tasks.isEmpty }

    /// Reserves a run for `invocation`. Returns nil when the trigger must be ignored.
    mutating func admit(_ invocation: ActionInvocation) -> UInt64? {
        if invocation.action.isExclusive, !exclusive.insert(invocation.source).inserted {
            statistics.dropped += 1
            return nil
        }
        nextID += 1
        statistics.started += 1
        return nextID
    }

    mutating func track(_ task: Task<Void, Never>, as id: UInt64) {
        tasks[id] = task
    }

    mutating func finish(_ id: UInt64, _ invocation: ActionInvocation, _ outcome: ActionOutcome) {
        tasks[id] = nil
        if invocation.action.isExclusive { exclusive.remove(invocation.source) }
        statistics.record(outcome)
    }
}

/// A stream of values from outside the screen, such as tokens of a model reply or progress of a page
/// load, and how each value changes the screen state.
///
/// A session that has a source attached waits for the next value without a timer: while the stream is
/// silent, nothing runs.
public struct Source<Element: Sendable>: Sendable {
    public typealias Apply = @Sendable (Element, inout SlotStore) -> Void

    let stream: AsyncStream<Element>
    let apply: Apply

    public init(_ stream: AsyncStream<Element>, apply: @escaping Apply) {
        self.stream = stream
        self.apply = apply
    }

    /// Every value replaces the value of `slot`.
    public init(_ stream: AsyncStream<Element>, into slot: SlotID<Element>) where Element: Equatable {
        self.init(stream) { element, store in
            store.set(slot, to: element)
        }
    }

    /// Every value is appended to the array in `slot`.
    public static func appending(_ stream: AsyncStream<Element>, to slot: SlotID<[Element]>) -> Self
    where Element: Equatable {
        Self(stream) { element, store in
            store.update(slot) { $0.append(element) }
        }
    }
}

private actor StoreCell {
    var store: SlotStore

    init(_ store: SlotStore) {
        self.store = store
    }

    func apply(_ body: ActionContext.Mutation) {
        body(&store)
    }
}

extension TUITestDriver {
    /// Runs the actions triggered so far, one after another, and applies their writes to `store`.
    /// Deadlines are measured on the driver's clock.
    @discardableResult
    public mutating func runTriggeredActions() async -> [ActionOutcome] {
        let cell = StoreCell(store)
        let context = ActionContext(transact: { await cell.apply($0) }, snapshot: { await cell.store })
        var outcomes: [ActionOutcome] = []
        for invocation in takeTriggeredActions() {
            outcomes.append(await ActionRun.outcome(of: invocation.action, context: context, clock: clock))
        }
        store = await cell.store
        return outcomes
    }
}
