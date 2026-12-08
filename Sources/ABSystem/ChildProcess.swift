#if canImport(Darwin)
internal import Darwin
#elseif canImport(Glibc)
internal import Glibc
#elseif canImport(Musl)
internal import Musl
#else
#error("unsupported platform")
#endif
internal import Foundation
internal import Synchronization

public enum ExitStatus: Sendable, Equatable {
    case exited(code: Int32)
    case signaled(signal: Int32)
}

/// Owns a spawned child: reaps it on a dedicated thread and lets async code wait for its exit.
public final class ChildProcess: Sendable {
    private struct State {
        var status: ExitStatus?
        var nextWaiterID = 0
        var waiters: [Int: CheckedContinuation<ExitStatus, any Error>] = [:]
        /// Waiters cancelled before they registered their continuation.
        var cancelledEarly: Set<Int> = []
        var callbacks: [@Sendable (ExitStatus) -> Void] = []
    }

    public let pid: Int32
    private let state = Mutex(State())

    /// Takes ownership of `pid`. The caller must not call `waitpid` on it.
    public init(pid: Int32) {
        // `kill` treats 0, 1 and negative ids as "many processes". Such a value must never get this far.
        precondition(pid > 1, "not a child process id: \(pid)")
        self.pid = pid
        Thread.detachNewThread { [self] in
            var raw: Int32 = 0
            var result: pid_t
            repeat {
                result = waitpid(pid, &raw, 0)
            } while result == -1 && errno == EINTR
            let status: ExitStatus = Self.decode(raw)
            let (waiters, callbacks) = state.withLock { current in
                current.status = status
                defer {
                    current.waiters.removeAll()
                    current.callbacks.removeAll()
                }
                return (Array(current.waiters.values), current.callbacks)
            }
            for waiter in waiters {
                waiter.resume(returning: status)
            }
            for callback in callbacks {
                callback(status)
            }
        }
    }

    /// Registers a handler invoked once the child has been reaped, or immediately if already exited.
    public func onExit(_ handler: @escaping @Sendable (ExitStatus) -> Void) {
        let existing = state.withLock { current -> ExitStatus? in
            if let status = current.status { return status }
            current.callbacks.append(handler)
            return nil
        }
        if let existing {
            handler(existing)
        }
    }

    /// The exit status, or nil while the process is running.
    public var exitStatus: ExitStatus? {
        state.withLock { $0.status }
    }

    /// Suspends until the process has exited. Throws `CancellationError` if the task is cancelled first.
    public func waitForExit() async throws -> ExitStatus {
        let id = state.withLock { state in
            state.nextWaiterID += 1
            return state.nextWaiterID
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<ExitStatus, any Error>? = state.withLock { state in
                    if let status = state.status { return .success(status) }
                    if state.cancelledEarly.remove(id) != nil { return .failure(CancellationError()) }
                    state.waiters[id] = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(with: immediate)
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<ExitStatus, any Error>? in
                if let waiter = state.waiters.removeValue(forKey: id) { return waiter }
                if state.status == nil { state.cancelledEarly.insert(id) }
                return nil
            }
            waiter?.resume(throwing: CancellationError())
        }
    }

    /// Sends a signal to the process, or to its whole process group.
    /// Does nothing once the process has been reaped, so a recycled pid is never signalled.
    public func signal(_ signal: Int32, group: Bool = false) {
        state.withLock { state in
            guard state.status == nil else { return }
            _ = kill(group ? -pid : pid, signal)
        }
    }

    private static func decode(_ raw: Int32) -> ExitStatus {
        let terminatingSignal = raw & 0x7f
        if terminatingSignal == 0 {
            return .exited(code: (raw >> 8) & 0xff)
        }
        return .signaled(signal: terminatingSignal)
    }
}

public enum Signals {
    public static let terminate: Int32 = SIGTERM
    public static let interrupt: Int32 = SIGINT
    public static let kill: Int32 = SIGKILL
    public static let abort: Int32 = SIGABRT

    /// Blocks `signals` for the calling thread. Threads created afterwards inherit the mask,
    /// so call this first thing in `main` and then receive the signals with `waitForever`.
    public static func block(_ signals: [Int32]) {
        var set = makeSet(signals)
        pthread_sigmask(SIG_BLOCK, &set, nil)
    }

    /// Parks the calling thread and calls `handler` for every blocked signal that arrives.
    public static func waitForever(_ signals: [Int32], handler: (Int32) -> Void) -> Never {
        var set = makeSet(signals)
        while true {
            var received: Int32 = 0
            if sigwait(&set, &received) == 0 {
                handler(received)
            }
        }
    }

    private static func makeSet(_ signals: [Int32]) -> sigset_t {
        var set = sigset_t()
        sigemptyset(&set)
        for signal in signals {
            sigaddset(&set, signal)
        }
        return set
    }
}
