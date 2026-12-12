internal import Foundation
internal import Synchronization

/// Runs `work` and waits for it on the calling thread. BrowserKit's daemon calls its extension from plain
/// threads (the main thread, the idle check, one thread per connection), never from Swift's cooperative pool,
/// so the wait blocks no task the work needs.
func waitFor<Value: Sendable>(_ work: @escaping @Sendable () async -> Value) -> Value {
    let handoff = Mutex<Value?>(nil)
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let value = await work()
        handoff.withLock { $0 = value }
        done.signal()
    }
    done.wait()
    guard let value = handoff.withLock({ $0 }) else { preconditionFailure("the task ended without a value") }
    return value
}
