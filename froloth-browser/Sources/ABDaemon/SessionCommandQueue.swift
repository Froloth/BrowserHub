internal import ABCore
internal import Synchronization

/// Serializes page commands per session on one consumer task so actor re-entrancy never interleaves
/// concurrent actions. An already-dequeued command keeps running until it completes or the session closes.
final class SessionCommandQueue: Sendable {
    private struct PendingJob: Sendable {
        var run: @Sendable () async -> Void
        var cancel: @Sendable () -> Void
    }

    private struct State: Sendable {
        var accepting = true
        var cancelled = false
        var pending: [PendingJob] = []
        var waiter: CheckedContinuation<Void, Never>?
        var consumer: Task<Void, Never>?
    }

    private let state = Mutex(State())

    init() {
        let consumer = Task { [weak self] in
            while let job = await self?.nextJob() {
                await job.run()
            }
        }
        state.withLock { $0.consumer = consumer }
    }

    private func nextJob() async -> PendingJob? {
        while true {
            let next: PendingJob? = state.withLock { state in
                if state.cancelled { return nil }
                if !state.pending.isEmpty {
                    return state.pending.removeFirst()
                }
                return nil
            }
            if let next {
                return next
            }
            let shouldExit = state.withLock { $0.cancelled || (!$0.accepting && $0.pending.isEmpty) }
            if shouldExit { return nil }
            await withCheckedContinuation { continuation in
                let wakeNow = state.withLock { state -> Bool in
                    if state.cancelled || !state.pending.isEmpty || (!state.accepting && state.pending.isEmpty) {
                        return true
                    }
                    state.waiter = continuation
                    return false
                }
                if wakeNow {
                    continuation.resume()
                }
            }
        }
    }

    func enqueue<T: Sendable>(
        _ work: @escaping @Sendable () async throws(ABError) -> T
    ) async throws(ABError) -> T {
        let outcome: Result<T, ABError> = await withCheckedContinuation { resume in
            let job = PendingJob(
                run: {
                    let result: Result<T, ABError>
                    do {
                        result = .success(try await work())
                    } catch let error as ABError {
                        result = .failure(error)
                    } catch {
                        result = .failure(ABError(.internalError, "\(error)"))
                    }
                    resume.resume(returning: result)
                },
                cancel: {
                    resume.resume(
                        returning: .failure(
                            ABError(.sessionNotFound, "the session is closing", hint: "open the session again")))
                }
            )
            let queued = state.withLock { state -> Bool in
                guard state.accepting, !state.cancelled else { return false }
                state.pending.append(job)
                state.waiter?.resume()
                state.waiter = nil
                return true
            }
            if !queued {
                job.cancel()
            }
        }
        switch outcome {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }

    func finish() async {
        let consumer = state.withLock { state -> Task<Void, Never>? in
            state.accepting = false
            state.waiter?.resume()
            state.waiter = nil
            return state.consumer
        }
        await consumer?.value
    }

    func cancel() {
        let (dropped, consumer) = state.withLock { state -> ([PendingJob], Task<Void, Never>?) in
            state.accepting = false
            state.cancelled = true
            let dropped = state.pending
            state.pending.removeAll()
            state.waiter?.resume()
            state.waiter = nil
            return (dropped, state.consumer)
        }
        consumer?.cancel()
        for job in dropped {
            job.cancel()
        }
    }
}
