internal import ABCore

/// Holds the control lease of every session and wakes whoever waits for a lease to change.
///
/// The leases are pure values; this actor only stores them and parks waiters. Nothing here runs on a
/// timer: a waiter sleeps until the lease changes, its deadline passes or its task is cancelled. Every
/// wait re-reads the lease after it resumes, so a lease that changed twice in between is still seen as
/// it is now.
actor SessionControlCoordinator {
    /// A lease as a waiter found it when its wait ended.
    struct Settled: Sendable, Equatable {
        var lease: ControlLease
        /// `urlChanged` of the last handback of the session. Nil when no person held it since it opened.
        var lastURLChanged: Bool?
        /// How many times the lease changed since the session opened.
        var epoch: UInt64
    }

    /// The outcome of a handback.
    struct Released: Sendable, Equatable {
        var release: ControlRelease
        var urlChanged: Bool
    }

    private struct Slot {
        var lease = ControlLease()
        var lastURLChanged: Bool?
        var epoch: UInt64 = 0
        var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    }

    private var slots: [SessionID: Slot] = [:]
    private var nextWaiterID: UInt64 = 0
    private let clock = ContinuousClock()

    func lease(of id: SessionID) -> ControlLease {
        slots[id]?.lease ?? ControlLease()
    }

    func settled(_ id: SessionID) -> Settled {
        let slot = slots[id] ?? Slot()
        return Settled(lease: slot.lease, lastURLChanged: slot.lastURLChanged, epoch: slot.epoch)
    }

    /// Changes the lease of a session. Waiters wake when the state is different afterwards.
    @discardableResult
    func update<Result: Sendable, Failure: Error>(
        _ id: SessionID,
        _ body: @Sendable (inout ControlLease) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        var slot = slots[id] ?? Slot()
        let before = slot.lease
        let result = try body(&slot.lease)
        store(slot, for: id, changedFrom: before)
        return result
    }

    /// Returns control to the agent and records whether the active tab moved since takeover.
    func release(
        _ id: SessionID, owner: ControlOwner?, force: Bool, currentURL: String
    ) throws(ABError) -> Released {
        var slot = slots[id] ?? Slot()
        let before = slot.lease
        let release = try slot.lease.release(owner: owner, force: force)
        let urlChanged = release.preTakeoverURL.map { $0 != currentURL }
        slot.lastURLChanged = urlChanged ?? slot.lastURLChanged
        store(slot, for: id, changedFrom: before)
        return Released(release: release, urlChanged: urlChanged ?? false)
    }

    /// Forgets the lease of a session that closed. Waiters wake and find the agent in control.
    func reset(_ id: SessionID) {
        guard let slot = slots.removeValue(forKey: id) else { return }
        for waiter in slot.waiters.values {
            waiter.resume()
        }
    }

    /// Waits while `shouldWait` holds for the lease, for at most `timeout`, and returns the lease as it
    /// is then. The lease is read again after every suspension.
    func settle(
        _ id: SessionID,
        timeout: Duration,
        while shouldWait: @Sendable (ControlLease) -> Bool
    ) async -> Settled {
        let deadline = clock.now + timeout
        while true {
            let current = settled(id)
            let remaining = clock.now.duration(to: deadline)
            guard shouldWait(current.lease), remaining > .zero, !Task.isCancelled else { return current }
            await waitForChange(of: id, since: current.epoch, atMost: remaining)
        }
    }

    /// Fails with `human_required` when a person holds the session.
    func requireAgent(_ id: SessionID) throws(ABError) {
        let current = lease(of: id)
        if current.isHumanControlled {
            throw ControlLease.humanRequired(current.state, session: id)
        }
    }

    var waiterCount: Int { slots.values.reduce(0) { $0 + $1.waiters.count } }

    private func store(_ slot: Slot, for id: SessionID, changedFrom before: ControlLease) {
        var next = slot
        if next.lease != before {
            next.epoch += 1
            let waiting = next.waiters
            next.waiters = [:]
            slots[id] = next
            for waiter in waiting.values {
                waiter.resume()
            }
        } else {
            slots[id] = next
        }
    }

    /// Returns when the lease changed after `epoch`, when `limit` passed, or when the task was cancelled.
    private func waitForChange(of id: SessionID, since epoch: UInt64, atMost limit: Duration) async {
        let sleepClock = clock
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.park(id, since: epoch) }
            group.addTask { try? await sleepClock.sleep(for: limit) }
            await group.next()
            group.cancelAll()
        }
    }

    private func park(_ id: SessionID, since epoch: UInt64) async {
        nextWaiterID += 1
        let waiterID = nextWaiterID
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // The lease may have changed, or the task may have been cancelled, before this ran.
                if Task.isCancelled || (slots[id]?.epoch ?? 0) != epoch {
                    continuation.resume()
                } else {
                    slots[id, default: Slot()].waiters[waiterID] = continuation
                }
            }
        } onCancel: {
            Task { await self.unpark(id, waiterID) }
        }
    }

    private func unpark(_ id: SessionID, _ waiterID: UInt64) {
        slots[id]?.waiters.removeValue(forKey: waiterID)?.resume()
    }
}
