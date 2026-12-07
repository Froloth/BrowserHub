/// What an `Action` closure may do to the screen state while it runs.
///
/// An action runs outside view evaluation and may suspend. It never holds the store: every read and
/// write goes through the owner of the store, so input handling continues while the action waits.
public struct ActionContext: Sendable {
    public typealias Mutation = @Sendable (inout SlotStore) -> Void

    private let transact: @Sendable (@escaping Mutation) async -> Void
    private let snapshot: @Sendable () async -> SlotStore

    public init(
        transact: @escaping @Sendable (@escaping Mutation) async -> Void,
        snapshot: @escaping @Sendable () async -> SlotStore
    ) {
        self.transact = transact
        self.snapshot = snapshot
    }

    public func value<Value>(of id: SlotID<Value>) async -> Value {
        await snapshot().value(of: id)
    }

    public func set<Value>(_ id: SlotID<Value>, to value: Value) async {
        await transact { store in
            store.set(id, to: value)
        }
    }

    public func update<Value>(_ id: SlotID<Value>, _ transform: @escaping @Sendable (inout Value) -> Void) async {
        await transact { store in
            store.update(id, transform)
        }
    }

    /// Applies several writes as one step, so no frame shows a state between them.
    public func transaction(_ body: @escaping Mutation) async {
        await transact(body)
    }
}

/// Work started by a control. `await` is allowed here and nowhere else in a screen.
public struct TUIAction: Sendable {
    public typealias Body = @Sendable (ActionContext) async throws -> Void

    /// While one run is in flight, further triggers from the same control are ignored.
    public var isExclusive: Bool
    /// The run is cancelled when it takes longer than this.
    public var timeout: Duration?
    public var body: Body

    public init(exclusive: Bool = false, timeout: Duration? = nil, body: @escaping Body) {
        self.isExclusive = exclusive
        self.timeout = timeout
        self.body = body
    }
}

/// An action together with the control that triggered it.
public struct ActionInvocation: Sendable {
    /// Identity of the control inside the view tree. Stable while the control stays on screen.
    public var source: Int
    public var action: TUIAction

    public init(source: Int, action: TUIAction) {
        self.source = source
        self.action = action
    }
}
