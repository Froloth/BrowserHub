/// Runs `operation` and fails with `ABError(.timeout)` if it has not finished within `duration`.
///
/// The clock is injected so tests can drive time manually.
public func withDeadline<T: Sendable, C: Clock>(
    _ duration: C.Duration,
    clock: C,
    what: String,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T where C.Duration == Duration {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await clock.sleep(for: duration)
            throw ABError(.timeout, "\(what) did not finish within \(duration)", retryable: true)
        }
        defer { group.cancelAll() }
        // The group always has two tasks, so `next()` cannot return nil here.
        guard let result = try await group.next() else {
            throw ABError(.timeout, "\(what) did not finish within \(duration)", retryable: true)
        }
        return result
    }
}
