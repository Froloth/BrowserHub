internal import ABRemote
internal import Darwin
internal import Foundation
internal import Synchronization

/// The first byte of a frame before the session is encrypted. Encrypted frames carry no tag.
enum RemoteWireTag: UInt8, Sendable {
    case pairHello = 0x01
    case pairChallenge = 0x02
    case pairComplete = 0x03
    case pairDone = 0x04
    case authHello = 0x10
    case authServerHello = 0x11
    case authFinish = 0x12
    case failure = 0x7F
}

/// The Mac's answer to a completed pairing, after tag `0x04`.
struct RemotePairDone: Codable, Sendable, Equatable {
    var ok: Bool
    var macName: String
}

/// Why the Mac ends a connection before the session is encrypted, after tag `0x7F`. The connection closes after it.
struct RemoteWireFailure: Error, Codable, Sendable, Equatable {
    var code: String
    var message: String
}

/// The bytes of one TCP connection under ``RemoteFrameStream``. `receive` returns nil when the peer closed the
/// connection; only one task receives at a time. `send` completes in call order.
protocol RemoteByteTransport: Sendable {
    func start()
    func cancel()
    func receive() async throws -> Data?
    func send(_ bytes: Data, completion: @escaping @Sendable ((any Error)?) -> Void)
}

/// Length-prefixed frames (``RemoteFrameCodec``) over one TCP connection. One task receives at a time; frames are
/// sent in the order of the calls to ``send(_:completion:)``.
final class RemoteFrameStream: Sendable {
    let transport: any RemoteByteTransport
    private let codec = Mutex(RemoteFrameCodec())

    init(_ transport: any RemoteByteTransport) {
        self.transport = transport
    }

    func start() {
        transport.start()
    }

    func cancel() {
        transport.cancel()
    }

    /// The next frame, or nil when the peer closed the connection.
    func receiveFrame() async throws -> Data? {
        while true {
            if let frame = try codec.withLock({ try $0.nextFrame() }) { return frame }
            guard let chunk = try await transport.receive() else { return nil }
            codec.withLock { $0.append(chunk) }
        }
    }

    /// Queues one frame. The order of calls is the order on the wire.
    func send(_ payload: Data, completion: @escaping @Sendable ((any Error)?) -> Void) {
        let framed: Data
        do {
            framed = try RemoteFrameCodec.frame(payload)
        } catch {
            completion(error)
            return
        }
        transport.send(framed, completion: completion)
    }

    func send(_ payload: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            send(payload) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func sendTagged(_ tag: RemoteWireTag, _ body: some Encodable) async throws {
        try await send(Data([tag.rawValue]) + RemoteWireCoder.encode(body))
    }

    /// The body of the next frame, which must carry `tag`. A failure frame from the peer is thrown.
    func receiveTagged<Body: Decodable>(_ tag: RemoteWireTag, as type: Body.Type) async throws -> Body {
        guard let frame = try await receiveFrame() else {
            throw RemoteWireFailure(code: "closed", message: "the peer closed the connection")
        }
        return try Self.decodeTagged(frame, tag, as: type)
    }

    static func decodeTagged<Body: Decodable>(_ frame: Data, _ tag: RemoteWireTag, as type: Body.Type) throws -> Body {
        let body = Data(frame.dropFirst())
        if frame.first == RemoteWireTag.failure.rawValue, tag != .failure {
            throw (try? RemoteWireCoder.decode(RemoteWireFailure.self, from: body))
                ?? RemoteWireFailure(code: "failure", message: "the peer refused")
        }
        guard frame.first == tag.rawValue else {
            throw RemoteWireFailure(code: "unexpected_frame", message: "expected frame 0x\(Self.hex(tag))")
        }
        do {
            return try RemoteWireCoder.decode(type, from: body)
        } catch {
            throw RemoteWireFailure(code: "bad_request", message: "the frame 0x\(Self.hex(tag)) is malformed")
        }
    }

    private static func hex(_ tag: RemoteWireTag) -> String {
        let digits = String(tag.rawValue, radix: 16, uppercase: true)
        return digits.count == 1 ? "0" + digits : digits
    }
}

/// AES-GCM frames of one authenticated connection: `Outgoing` sealed with ``RemoteSessionCipher``, `Incoming`
/// opened with it. The Mac sends ``RemoteServerMessage`` and receives ``RemoteClientEnvelope``; a phone the
/// other way round. Any error ends the connection.
actor RemoteSecureChannel<Outgoing: Encodable & Sendable, Incoming: Decodable & Sendable> {
    private var cipher: RemoteSessionCipher
    private let stream: RemoteFrameStream

    init(cipher: RemoteSessionCipher, stream: RemoteFrameStream) {
        self.cipher = cipher
        self.stream = stream
    }

    /// Seals and queues in one step on this actor, so counters and wire order always agree.
    func send(_ message: Outgoing) async throws {
        let sealed = try cipher.seal(try RemoteWireCoder.encode(message))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            stream.send(sealed) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    /// The next message, or nil when the peer closed the connection.
    func receive() async throws -> Incoming? {
        guard let frame = try await stream.receiveFrame() else { return nil }
        return try RemoteWireCoder.decode(Incoming.self, from: try cipher.open(frame))
    }
}

/// One accepted TCP socket of the bridge. A read source runs only while a receive waits, so a quiet phone holds no
/// thread; writes run in call order on a serial queue, which also closes the socket after the last of them.
final class RemoteSocketConnection: RemoteByteTransport {
    private struct State {
        var source: (any DispatchSourceRead)?
        var waiter: CheckedContinuation<Data?, any Error>?
        var suspended = true
        var cancelled = false
    }

    private let descriptor: Int32
    private let state: Mutex<State>
    private let writer = DispatchQueue(label: "dev.browserhub.remote.socket.write")
    private static let reader = DispatchQueue(label: "dev.browserhub.remote.socket.read")

    /// Takes ownership of `descriptor`, a connected blocking socket.
    init(descriptor: Int32) {
        self.descriptor = descriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.reader)
        source.setCancelHandler { [writer] in writer.async { _ = Darwin.close(descriptor) } }
        source.activate()
        source.suspend()
        state = Mutex(State(source: source))
        state.withLock { $0.source?.setEventHandler { [weak self] in self?.readable() } }
    }

    deinit {
        cancel()
    }

    func start() {}

    /// Ends the connection once: wakes a waiting receive and a blocked write, then closes the socket after the
    /// queued writes.
    func cancel() {
        let waiter = state.withLock { state -> CheckedContinuation<Data?, any Error>? in
            guard !state.cancelled else { return nil }
            state.cancelled = true
            _ = Darwin.shutdown(descriptor, SHUT_RDWR)
            if state.suspended { state.source?.resume() }
            state.suspended = false
            state.source?.cancel()
            state.source = nil
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(throwing: POSIXError(.ECANCELED))
    }

    func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            let cancelled = state.withLock { state in
                guard !state.cancelled else { return true }
                state.waiter = continuation
                if state.suspended {
                    state.suspended = false
                    state.source?.resume()
                }
                return false
            }
            if cancelled { continuation.resume(throwing: POSIXError(.ECANCELED)) }
        }
    }

    func send(_ bytes: Data, completion: @escaping @Sendable ((any Error)?) -> Void) {
        writer.async { [self] in completion(writeAll(bytes)) }
    }

    /// Reads what arrived for the waiting receive, then pauses the source until the next one.
    private func readable() {
        let delivery = state.withLock { state -> (CheckedContinuation<Data?, any Error>, Result<Data?, any Error>)? in
            guard !state.cancelled, let waiter = state.waiter, let result = RemoteSocket.read(descriptor) else {
                return nil
            }
            state.waiter = nil
            state.suspended = true
            state.source?.suspend()
            return (waiter, result)
        }
        guard let (waiter, result) = delivery else { return }
        waiter.resume(with: result)
    }

    /// Runs on `writer`, where the socket is closed, so the descriptor stays open while this writes.
    private func writeAll(_ bytes: Data) -> (any Error)? {
        guard !state.withLock({ $0.cancelled }) else { return POSIXError(.ECANCELED) }
        return bytes.withUnsafeBytes { raw -> (any Error)? in
            guard let base = raw.baseAddress else { return nil }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(descriptor, base + offset, raw.count - offset)
                if written >= 0 {
                    offset += written
                } else if errno == EAGAIN {
                    var request = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                    _ = Darwin.poll(&request, 1, 1_000)
                } else if errno != EINTR {
                    return RemoteSocket.error(errno)
                }
            }
            return nil
        }
    }
}

/// POSIX socket helpers of the bridge.
enum RemoteSocket {
    static func error(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    /// Throws `errno` when a call returned a negative result.
    static func check(_ result: Int32) throws {
        if result < 0 { throw error(errno) }
    }

    static func enable(_ descriptor: Int32, _ level: Int32, _ option: Int32) throws {
        var one: Int32 = 1
        try check(setsockopt(descriptor, level, option, &one, socklen_t(MemoryLayout<Int32>.size)))
    }

    /// Makes an accepted socket blocking (BSD sockets inherit `O_NONBLOCK` from the listener), close-on-exec,
    /// free of `SIGPIPE` and without Nagle's delay.
    static func prepareAccepted(_ descriptor: Int32) throws {
        try check(fcntl(descriptor, F_SETFD, FD_CLOEXEC))
        let flags = fcntl(descriptor, F_GETFL)
        try check(flags)
        try check(fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK))
        try enable(descriptor, SOL_SOCKET, SO_NOSIGPIPE)
        try enable(descriptor, IPPROTO_TCP, TCP_NODELAY)
    }

    /// One read that does not block: the bytes, nil data when the peer closed, or nil when nothing is ready yet.
    static func read(_ descriptor: Int32) -> Result<Data?, any Error>? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.recv(descriptor, raw.baseAddress, raw.count, MSG_DONTWAIT)
            }
            if count > 0 { return .success(Data(buffer[..<count])) }
            if count == 0 { return .success(nil) }
            if errno == EAGAIN { return nil }
            if errno != EINTR { return .failure(error(errno)) }
        }
    }
}
