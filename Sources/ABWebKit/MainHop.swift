public import ABCore
internal import Dispatch
internal import Foundation
internal import Synchronization

/// Runs WebKit work on the main actor from a daemon thread and waits for its answer with a deadline. WKWebView lives
/// only on the main thread, which runs AppKit (the menu app) or a dispatch main loop (`browserctl daemon`).
public enum MainHop {
    private final class Box<T: Sendable>: Sendable {
        let value = Mutex<Result<T, ABError>?>(nil)
        let done = DispatchSemaphore(value: 0)
    }

    /// The error of a hop that ran out of time. After input was sent, its effect is unknown.
    public static func timedOut(_ seconds: Double) -> ABError {
        ABError(
            .timeout, "the WebKit host did not answer within \(Int(seconds)) s",
            hint: "read the page before you retry; the effect is unknown")
    }

    /// Calls `body` on the main actor and waits up to `seconds` until it calls its completion.
    public static func run<T: Sendable>(
        seconds: Double = 20,
        _ body: @escaping @MainActor @Sendable (_ finish: @escaping @Sendable (Result<T, ABError>) -> Void) -> Void
    ) throws(ABError) -> T {
        guard !Thread.isMainThread else {
            throw ABError(.internalError, "a WebKit call came from the main thread, which would wait for itself")
        }
        let box = Box<T>()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                body { result in
                    let first = box.value.withLock { stored in
                        guard stored == nil else { return false }
                        stored = result
                        return true
                    }
                    if first { box.done.signal() }
                }
            }
        }
        guard box.done.wait(timeout: .now() + seconds) == .success, let result = box.value.withLock({ $0 }) else {
            throw timedOut(seconds)
        }
        return try result.get()
    }

    /// Calls a synchronous `body` on the main actor.
    public static func sync<T: Sendable>(
        seconds: Double = 20, _ body: @escaping @MainActor @Sendable () throws(ABError) -> T
    ) throws(ABError) -> T {
        try run(seconds: seconds) { finish in
            do throws(ABError) {
                finish(.success(try body()))
            } catch {
                finish(.failure(error))
            }
        }
    }
}
