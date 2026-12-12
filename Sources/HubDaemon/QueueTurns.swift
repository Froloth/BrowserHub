public import ABCore
public import ABDaemon
public import BrowserKit
internal import Foundation

/// The automated Chrome engine's write queue on BrowserKit's `QueueCoordination`, so one queue, and
/// `browserctl status`, cover every engine.
public final class QueueTurns: WriteTurns {
    private let queue: QueueCoordination

    public init(_ queue: QueueCoordination) {
        self.queue = queue
    }

    public func take(
        _ resource: String, by holder: TurnHolder, purpose: String, seconds: Double
    ) async throws(ABError) {
        let identity = SessionIdentity(
            agent: holder.agent, session: holder.session, project: holder.project, pid: holder.pid,
            processStart: holder.processStart)
        // `acquire` blocks its thread while it waits, so it gets one of its own instead of a pooled one.
        let outcome: Result<Void, ABError> = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                do {
                    _ = try self.queue.acquire(resource, by: identity, purpose: purpose, seconds: seconds)
                    continuation.resume(returning: .success(()))
                } catch let error as BrowserError where error.kind == .busy {
                    continuation.resume(returning: .failure(
                        ABError(.busy, error.message, hint: "retry once that session is done", retryable: true)))
                } catch {
                    continuation.resume(returning: .failure(ABError(.internalError, "write queue: \(error)")))
                }
            }
        }
        try outcome.get()
    }

    // `release` and `releaseAll` never wait, so these satisfy the async requirements synchronously.
    public func give(_ resource: String, by session: String) {
        queue.release(resource, by: session)
    }

    public func giveAll(by session: String) {
        queue.releaseAll(session)
    }
}
