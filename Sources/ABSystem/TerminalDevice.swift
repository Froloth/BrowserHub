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

public struct TerminalSize: Sendable, Equatable {
    public var cols: Int
    public var rows: Int

    public init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
    }
}

/// A terminal as a program sees it: raw mode, size, input bytes, size changes and frame output.
///
/// Nothing happens implicitly. The terminal stays in the mode it was found in until `enterRawMode()`,
/// and `restore()` puts that mode back; it is safe to call `restore()` more than once and from a signal
/// or exit path of the application. The device does not own its descriptors and never closes them.
///
/// Input is read by one thread that sleeps in `poll` and output is written by another that sleeps until
/// there is a frame, so an idle terminal costs no CPU and a slow terminal blocks no task.
public final class TerminalDevice: Sendable {
    public enum Event: Sendable, Equatable {
        /// Bytes exactly as the terminal sent them. `TerminalInputParser` turns them into keys.
        case input([UInt8])
        case resize(TerminalSize)
    }

    private let channel: TerminalChannel

    /// - Parameters:
    ///   - input: The descriptor to read keys from, usually standard input.
    ///   - output: The descriptor to write frames to and to ask for the size, usually standard output.
    public init(input: CInt, output: CInt) throws(SystemError) {
        channel = try TerminalChannel(input: input, output: output)
    }

    deinit {
        channel.close()
    }

    /// True when the input descriptor is a terminal.
    public var isTerminal: Bool { isatty(channel.input) == 1 }

    /// True when the terminal neither echoes input nor waits for a full line.
    public var isRawMode: Bool {
        var attributes = termios()
        guard tcgetattr(channel.input, &attributes) == 0 else { return false }
        return attributes.c_lflag & tcflag_t(ICANON | ECHO) == 0
    }

    /// Switches the terminal to raw mode: every byte arrives at once and unchanged, nothing is echoed
    /// and no key raises a signal. The mode found by the first call is remembered for `restore()`.
    public func enterRawMode() throws(SystemError) {
        var current = termios()
        guard tcgetattr(channel.input, &current) == 0 else { throw .last("tcgetattr") }
        var raw = current
        cfmakeraw(&raw)
        guard tcsetattr(channel.input, TCSANOW, &raw) == 0 else { throw .last("tcsetattr") }
        channel.remember(current)
    }

    /// Puts back the mode the terminal had before `enterRawMode()`. Does nothing when the terminal is
    /// not in raw mode because of this device. Returns false when the terminal refused.
    @discardableResult
    public func restore() -> Bool {
        channel.restore()
    }

    public func size() throws(SystemError) -> TerminalSize {
        try channel.size()
    }

    /// Input and size changes, from now until the terminal closes, `close()` is called or the consumer
    /// stops. A device has one reader: a second stream ends at once.
    public func events() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        guard channel.startReading(continuation) else {
            continuation.finish()
            return stream
        }
        continuation.onTermination = { [channel] _ in channel.stopReading() }
        return stream
    }

    /// Writes one frame. Returns when the terminal took all of it; frames are written in call order.
    public func writeFrame(_ bytes: [UInt8]) async throws(SystemError) {
        let result: Result<Void, SystemError> = await withCheckedContinuation { continuation in
            channel.enqueue(TerminalChannel.WriteJob(bytes: bytes, continuation: continuation))
        }
        try result.get()
    }

    /// Stops reading and writing and restores the terminal mode. Frames still waiting fail.
    public func close() {
        channel.close()
    }
}

/// The descriptors, threads and state behind a `TerminalDevice`. The threads hold the channel, not the
/// device, so dropping the device closes the channel.
final class TerminalChannel: Sendable {
    struct WriteJob: Sendable {
        var bytes: [UInt8]
        var continuation: CheckedContinuation<Result<Void, SystemError>, Never>
    }

    private struct State {
        var saved: termios?
        var jobs: [WriteJob] = []
        var isClosed = false
        var isReading = false
        var isWriting = false
    }

    let input: CInt
    let output: CInt
    /// A byte here stops the reader.
    private let control: (readEnd: CInt, writeEnd: CInt)
    /// One byte here per waiting frame; end of file stops the writer.
    private let work: (readEnd: CInt, writeEnd: CInt)
    private let state = Mutex(State())

    init(input: CInt, output: CInt) throws(SystemError) {
        self.input = input
        self.output = output
        control = try Descriptor.makePipe()
        do throws(SystemError) {
            work = try Descriptor.makePipe()
        } catch {
            Descriptor.closeQuietly(control.readEnd)
            Descriptor.closeQuietly(control.writeEnd)
            throw error
        }
    }

    deinit {
        // The threads keep the channel alive, so both have ended and nobody uses the pipes.
        for descriptor in [control.readEnd, control.writeEnd, work.readEnd, work.writeEnd] {
            Descriptor.closeQuietly(descriptor)
        }
    }

    func remember(_ attributes: termios) {
        state.withLock { state in
            if state.saved == nil { state.saved = attributes }
        }
    }

    func restore() -> Bool {
        let saved = state.withLock { state -> termios? in
            defer { state.saved = nil }
            return state.saved
        }
        guard var attributes = saved else { return true }
        return tcsetattr(input, TCSANOW, &attributes) == 0
    }

    func size() throws(SystemError) -> TerminalSize {
        var window = winsize()
        guard ioctl(output, UInt(TIOCGWINSZ), &window) == 0 else { throw .last("ioctl(TIOCGWINSZ)") }
        return TerminalSize(cols: Int(window.ws_col), rows: Int(window.ws_row))
    }

    func close() {
        let waiting = state.withLock { state -> [WriteJob]? in
            guard !state.isClosed else { return nil }
            state.isClosed = true
            defer { state.jobs = [] }
            return state.jobs
        }
        guard let waiting else { return }
        _ = restore()
        stopReading()
        Self.signal(work.writeEnd, 0)
        for job in waiting {
            job.continuation.resume(returning: .failure(SystemError(function: "write", code: EBADF)))
        }
    }

    // MARK: Writing

    func enqueue(_ job: WriteJob) {
        let outcome = state.withLock { state -> (accepted: Bool, startsThread: Bool) in
            guard !state.isClosed else { return (false, false) }
            state.jobs.append(job)
            defer { state.isWriting = true }
            return (true, !state.isWriting)
        }
        guard outcome.accepted else {
            job.continuation.resume(returning: .failure(SystemError(function: "write", code: EBADF)))
            return
        }
        if outcome.startsThread {
            Thread.detachNewThread { [self] in writeLoop() }
        }
        Self.signal(work.writeEnd, 1)
    }

    private func writeLoop() {
        while true {
            var token: UInt8 = 0
            let count = read(work.readEnd, &token, 1)
            if count < 0, errno == EINTR { continue }
            guard count == 1, token == 1 else { return }
            let job = state.withLock { $0.jobs.isEmpty ? nil : $0.jobs.removeFirst() }
            guard let job else { continue }
            job.continuation.resume(returning: writeAll(job.bytes))
        }
    }

    private func writeAll(_ bytes: [UInt8]) -> Result<Void, SystemError> {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withContiguousStorageIfAvailable { rest in
                write(output, rest.baseAddress, rest.count)
            } ?? -1
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .failure(.last("write"))
            }
            sent += count
        }
        return .success(())
    }

    // MARK: Reading

    func startReading(_ continuation: AsyncStream<TerminalDevice.Event>.Continuation) -> Bool {
        let starts = state.withLock { state -> Bool in
            guard !state.isClosed, !state.isReading else { return false }
            state.isReading = true
            return true
        }
        guard starts else { return false }
        // Subscribed here, not on the thread, so a size change right after this call is not missed.
        let watch = SizeWatch(subscription: WindowChangeSignal.subscribe(), last: try? size())
        Thread.detachNewThread { [self] in
            readLoop(continuation, watch)
            watch.subscription.map(WindowChangeSignal.unsubscribe)
            continuation.finish()
        }
        return true
    }

    func stopReading() {
        Self.signal(control.writeEnd, 1)
    }

    private struct SizeWatch: Sendable {
        var subscription: WindowChangeSignal.Subscription?
        var last: TerminalSize?
    }

    private func readLoop(_ continuation: AsyncStream<TerminalDevice.Event>.Continuation, _ watch: SizeWatch) {
        var descriptors = [input, control.readEnd, watch.subscription?.readEnd ?? -1].map { descriptor in
            pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        }
        var lastSize = watch.last
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let ready = poll(&descriptors, nfds_t(descriptors.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if descriptors[1].revents != 0 { return }
            if descriptors[2].revents != 0, let subscription = watch.subscription {
                WindowChangeSignal.drain(subscription)
                if let size = try? size(), size != lastSize {
                    lastSize = size
                    continuation.yield(.resize(size))
                }
            }
            guard descriptors[0].revents != 0 else { continue }
            let count = read(input, &buffer, buffer.count)
            if count > 0 {
                continuation.yield(.input(Array(buffer[..<count])))
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                // End of file or a closed terminal.
                return
            }
        }
    }

    private static func signal(_ descriptor: CInt, _ token: UInt8) {
        var byte = token
        _ = write(descriptor, &byte, 1)
    }
}

/// Delivers `SIGWINCH` to reader threads through pipes, the only thing a signal handler may safely do.
///
/// The pipes of a slot are created once and never closed, so the handler can never write to a
/// descriptor that was closed and handed out again for something else.
enum WindowChangeSignal {
    struct Subscription: Sendable {
        var slot: Int
        var readEnd: CInt
    }

    private final class Slot: Sendable {
        let isActive = Atomic<Bool>(false)
        let writeEnd = Atomic<CInt>(-1)
        let readEnd = Atomic<CInt>(-1)
    }

    /// More terminals than this in one process get no size change events.
    private static let slots: [Slot] = (0..<16).map { _ in Slot() }
    private static let isInstalled = Mutex(false)

    static func subscribe() -> Subscription? {
        for (index, slot) in slots.enumerated() {
            guard slot.isActive.compareExchange(expected: false, desired: true, ordering: .sequentiallyConsistent)
                .exchanged else { continue }
            if slot.readEnd.load(ordering: .sequentiallyConsistent) < 0 {
                guard let pipe = try? Descriptor.makePipe() else {
                    slot.isActive.store(false, ordering: .sequentiallyConsistent)
                    return nil
                }
                for descriptor in [pipe.readEnd, pipe.writeEnd] {
                    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
                }
                slot.readEnd.store(pipe.readEnd, ordering: .sequentiallyConsistent)
                slot.writeEnd.store(pipe.writeEnd, ordering: .sequentiallyConsistent)
            }
            let subscription = Subscription(slot: index, readEnd: slot.readEnd.load(ordering: .sequentiallyConsistent))
            drain(subscription)
            install()
            return subscription
        }
        return nil
    }

    static func unsubscribe(_ subscription: Subscription) {
        slots[subscription.slot].isActive.store(false, ordering: .sequentiallyConsistent)
    }

    /// Empties the pipe: several signals in a row are one size change.
    static func drain(_ subscription: Subscription) {
        var buffer = [UInt8](repeating: 0, count: 64)
        while read(subscription.readEnd, &buffer, buffer.count) > 0 {}
    }

    private static func install() {
        isInstalled.withLock { installed in
            guard !installed else { return }
            installed = true
            _ = signal(SIGWINCH) { _ in Self.notify() }
        }
    }

    /// Runs in the signal handler: atomic loads and `write` only.
    private static func notify() {
        let saved = errno
        for slot in slots where slot.isActive.load(ordering: .relaxed) {
            let descriptor = slot.writeEnd.load(ordering: .relaxed)
            guard descriptor >= 0 else { continue }
            var byte: UInt8 = 1
            _ = write(descriptor, &byte, 1)
        }
        errno = saved
    }
}
