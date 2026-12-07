/// A typed handle for one value in a `SlotStore`. It is valid only for the store that made it.
public struct SlotID<Value: Sendable & Equatable>: Sendable, Hashable {
    public let index: Int

    init(index: Int) {
        self.index = index
    }

    /// A two-way reference to this slot, for controls that write as well as read.
    public var binding: TUIBinding<Value> { TUIBinding(self) }
}

/// The reactive state of one screen: a list of typed values with a change mask and a generation counter.
///
/// The store is a value. A copy is a consistent snapshot, which is how a render pass reads state while
/// input keeps changing the original.
public struct SlotStore: Sendable {
    private var values: [any Sendable] = []

    /// Counts the writes that changed a value. It never decreases.
    public private(set) var generation: UInt64 = 0
    /// Slots changed since the last `takeDirty()`.
    public private(set) var dirty = SlotMask()

    public init() {}

    public var count: Int { values.count }

    public mutating func makeSlot<Value>(_ initial: Value) -> SlotID<Value> {
        values.append(initial)
        return SlotID(index: values.count - 1)
    }

    /// Reads a slot without recording a dependency.
    public func value<Value>(of id: SlotID<Value>) -> Value {
        guard values.indices.contains(id.index), let value = values[id.index] as? Value else {
            preconditionFailure("slot \(id.index) does not belong to this store")
        }
        return value
    }

    /// Writes a slot. A value equal to the stored one is dropped: the generation and the dirty mask stay
    /// as they are, and the result is false.
    @discardableResult
    public mutating func set<Value>(_ id: SlotID<Value>, to newValue: Value) -> Bool {
        guard value(of: id) != newValue else { return false }
        values[id.index] = newValue
        generation += 1
        dirty.insert(id.index)
        return true
    }

    @discardableResult
    public mutating func update<Value>(_ id: SlotID<Value>, _ transform: (inout Value) -> Void) -> Bool {
        var next = value(of: id)
        transform(&next)
        return set(id, to: next)
    }

    /// Stores a value that a render pass computed and already used, such as a view's rectangle. The
    /// generation advances but the slot is not marked dirty: nothing needs to be evaluated again.
    @discardableResult
    mutating func absorb<Value>(_ id: SlotID<Value>, _ newValue: Value) -> Bool {
        guard value(of: id) != newValue else { return false }
        values[id.index] = newValue
        generation += 1
        return true
    }

    /// Returns the slots changed since the previous call and clears the mask.
    public mutating func takeDirty() -> SlotMask {
        defer { dirty = SlotMask() }
        return dirty
    }

    /// Runs `body` and reports every slot it read. The reads are recorded in the `SlotReader` passed to
    /// `body`, so no global or task-local state is involved.
    public func withDependencyTracking<Result>(
        _ body: (inout SlotReader) -> Result
    ) -> (result: Result, mask: SlotMask) {
        var reader = SlotReader(store: self)
        let result = body(&reader)
        return (result, reader.mask)
    }
}

/// Reads slots during view evaluation and records which ones were read.
public struct SlotReader {
    private let store: SlotStore
    public private(set) var mask = SlotMask()

    init(store: SlotStore) {
        self.store = store
    }

    public mutating func read<Value>(_ id: SlotID<Value>) -> Value {
        mask.insert(id.index)
        return store.value(of: id)
    }

    public mutating func read<Value>(_ binding: TUIBinding<Value>) -> Value {
        read(binding.id)
    }

    public subscript<Value>(id: SlotID<Value>) -> Value {
        mutating get { read(id) }
    }
}

/// A two-way reference to a slot.
public struct TUIBinding<Value: Sendable & Equatable>: Sendable, Equatable {
    public let id: SlotID<Value>

    public init(_ id: SlotID<Value>) {
        self.id = id
    }

    /// Reads the value without recording a dependency.
    public func value(in store: SlotStore) -> Value {
        store.value(of: id)
    }

    @discardableResult
    public func set(_ newValue: Value, in store: inout SlotStore) -> Bool {
        store.set(id, to: newValue)
    }
}

/// Declares a slot handle on a view and projects its binding: `@Slot var filter: SlotID<String>` gives
/// `filter` for reads through a `SlotReader` and `$filter` for controls.
@propertyWrapper
public struct Slot<Value: Sendable & Equatable>: Sendable {
    public let wrappedValue: SlotID<Value>

    public init(wrappedValue: SlotID<Value>) {
        self.wrappedValue = wrappedValue
    }

    public var projectedValue: TUIBinding<Value> { TUIBinding(wrappedValue) }
}
