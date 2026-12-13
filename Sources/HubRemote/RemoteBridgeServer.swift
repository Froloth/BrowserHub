internal import ABRemote
internal import CryptoKit
internal import Darwin
internal import Foundation
internal import Synchronization

enum RemoteBridgeEvent: Sendable, Equatable {
    case paired(PairedMobileDevice)
    case connected(PairedMobileDevice)
    case disconnected(PairedMobileDevice)
}

struct RemoteBridgeConfiguration: Sendable {
    /// The address ``RemoteBridgeServer/start()`` listens on. Never `0.0.0.0` unless the owner passed it. Swiftail
    /// hands its tailnet connections to ``RemoteBridgeServer/accept(transport:)`` instead and leaves it unused.
    var host: String
    /// Zero picks a free port.
    var port: UInt16
    var store: RemoteHostStore
    var identity: RemoteHostIdentity
    var context: RemoteBridgeContext
    /// Asked after the phone proved it knows the pairing secret, before it is stored. Nil accepts: the secret
    /// came from the QR code the owner showed.
    var confirmPairing: (@Sendable (_ sas: String, _ device: PairedMobileDevice) async -> Bool)?
    /// How long a connection may take to pair or authenticate.
    var handshakeTimeout: Duration = .seconds(120)
}

/// The bridge of `browserctl remote`: pairing (`0x01`…`0x04`) and authenticated sessions (`0x10`…`0x12`, then AES-GCM
/// frames) on one port, over the kernel's TCP stack (``start()``) or any other byte transport
/// (``accept(transport:)``), such as a Swiftail tailnet connection.
final class RemoteBridgeServer: Sendable {
    struct State {
        var listener: RemoteSocketListener?
        var claimedOffers: Set<UUID> = []
        var streams: [ObjectIdentifier: RemoteFrameStream] = [:]
    }

    let configuration: RemoteBridgeConfiguration
    let events: AsyncStream<RemoteBridgeEvent>
    let eventSink: AsyncStream<RemoteBridgeEvent>.Continuation
    let state = Mutex(State())
    private static let queue = DispatchQueue(label: "dev.browserhub.remote.listener")

    init(configuration: RemoteBridgeConfiguration) {
        self.configuration = configuration
        (events, eventSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(16))
    }

    var log: @Sendable (String) -> Void { configuration.context.log }

    /// Listens and returns the port. Throws when the address cannot be bound, for example when it is in use.
    func start() async throws -> UInt16 {
        let (host, port) = (configuration.host, configuration.port)
        let accept: @Sendable (Int32) -> Void = { [weak self] descriptor in
            self?.accept(transport: RemoteSocketConnection(descriptor: descriptor))
        }
        // Off the cooperative pool: resolving a host name may block.
        let listener = try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result { try RemoteSocketListener(host: host, port: port, accept: accept) })
            }
        }
        state.withLock { $0.listener = listener }
        return listener.port
    }

    /// Stops listening, ends every connection and waits up to five seconds for their sessions to go back.
    func stop() async {
        let (listener, streams) = state.withLock { state in
            let listener = state.listener
            state.listener = nil
            return (listener, Array(state.streams.values))
        }
        listener?.cancel()
        streams.forEach { $0.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while state.withLock({ !$0.streams.isEmpty }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        eventSink.finish()
    }

    /// Serves one connected transport: pairing or an authenticated session. ``stop()`` cancels it.
    func accept(transport: any RemoteByteTransport) {
        let stream = RemoteFrameStream(transport)
        let key = ObjectIdentifier(stream)
        state.withLock { $0.streams[key] = stream }
        stream.start()
        Task {
            await self.serve(stream)
            stream.cancel()
            self.state.withLock { _ = $0.streams.removeValue(forKey: key) }
        }
    }

    private func serve(_ stream: RemoteFrameStream) async {
        let timeout = configuration.handshakeTimeout
        let watchdog = Task {
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { stream.cancel() }
        }
        do {
            guard let first = try await stream.receiveFrame() else {
                watchdog.cancel()
                return
            }
            switch first.first {
            case RemoteWireTag.pairHello.rawValue:
                try await pair(first, stream: stream)
                watchdog.cancel()
            case RemoteWireTag.authHello.rawValue:
                let verified = try await authenticate(first, stream: stream)
                watchdog.cancel()
                await runSession(device: verified.device, cipher: verified.cipher, stream: stream)
            default:
                throw RemoteWireFailure(code: "unexpected_frame", message: "expected a pairing or session hello")
            }
        } catch {
            watchdog.cancel()
            let failure = Self.wireFailure(error)
            log("refused a connection: \(failure.code)\(Self.errorDetail(error, failure))")
            try? await stream.sendTagged(.failure, failure)
        }
    }

    private func authenticate(
        _ frame: Data, stream: RemoteFrameStream
    ) async throws -> (device: PairedMobileDevice, cipher: RemoteSessionCipher) {
        let hello = try RemoteFrameStream.decodeTagged(frame, .authHello, as: RemoteAuthClientHello.self)
        let registry = try configuration.store.loadRegistry()
        var handshake = try RemoteHandshakeServer(macSigningKey: configuration.identity.signingPublicKey)
        let signingKey = configuration.identity.signingKey
        let serverHello = try handshake.receive(hello, registry: registry) { try signingKey.signature(for: $0) }
        try await stream.sendTagged(.authServerHello, serverHello)
        let finish = try await stream.receiveTagged(.authFinish, as: RemoteAuthClientFinish.self)
        let verified = try handshake.receive(finish)
        _ = try? configuration.store.updateRegistry { $0.markSeen(id: verified.device.id, at: Date()) }
        return verified
    }

    /// The encrypted session: one reader, one worker for the messages that reach the daemon, and a watchdog that
    /// ends a connection that went quiet. The session goes back to the agent when any of them ends it.
    private func runSession(device: PairedMobileDevice, cipher: RemoteSessionCipher, stream: RemoteFrameStream) async {
        let channel = RemoteSecureChannel<RemoteServerMessage, RemoteClientEnvelope>(cipher: cipher, stream: stream)
        let controller = RemoteSessionController(device: device, context: configuration.context) { message in
            try await channel.send(message)
        }
        let inputs = RemoteInputQueue()
        let heartbeat = RemoteHeartbeat()
        let watchdog = heartbeat.watch(timeout: configuration.context.settings.heartbeatTimeout) {
            stream.cancel()
        }
        let worker = Task {
            while let envelope = await inputs.next() { await controller.handle(envelope) }
        }
        log("\(device.name) connected")
        eventSink.yield(.connected(device))
        do {
            try await controller.start()
            while let envelope = try await channel.receive() {
                heartbeat.beat()
                switch envelope.message {
                case .heartbeat: try await channel.send(.heartbeat)
                case .frameAck(let sequence): await controller.acknowledge(sequence)
                default: await inputs.push(envelope)
                }
            }
        } catch {
            log("the connection of \(device.name) ended: \(Self.wireFailure(error).code)")
        }
        await controller.markDisconnected()
        await inputs.finish()
        watchdog.cancel()
        await worker.value
        await controller.close()
        stream.cancel()
        log("\(device.name) disconnected")
        eventSink.yield(.disconnected(device))
    }

    /// For `internal_error` only: the error's type, domain and code, which carry no payload, key or URL.
    static func errorDetail(_ error: any Error, _ failure: RemoteWireFailure) -> String {
        guard failure.code == "internal_error" else { return "" }
        let bridged = error as NSError
        return " (\(type(of: error)) \(bridged.domain) \(bridged.code))"
    }

    static func wireFailure(_ error: any Error) -> RemoteWireFailure {
        switch error {
        case let failure as RemoteWireFailure:
            failure
        case RemoteCryptoError.unknownDevice:
            RemoteWireFailure(code: "unknown_device", message: "this phone is not paired with this Mac")
        case RemoteCryptoError.revokedDevice:
            RemoteWireFailure(code: "revoked_device", message: "this phone's pairing was revoked")
        case RemoteCryptoError.unsupportedVersion:
            RemoteWireFailure(code: "unsupported_version", message: "the handshake version is not supported")
        case is RemoteCryptoError:
            RemoteWireFailure(code: "auth_failed", message: "the handshake did not verify")
        case is DecodingError:
            RemoteWireFailure(code: "bad_request", message: "a message could not be read")
        default:
            RemoteWireFailure(code: "internal_error", message: "the Mac could not complete the request")
        }
    }
}

/// When the phone was last heard from.
final class RemoteHeartbeat: Sendable {
    private let last = Mutex(ContinuousClock.now)

    func beat() {
        last.withLock { $0 = .now }
    }

    /// Calls `expire` once when nothing was heard for `timeout`.
    func watch(timeout: Duration, expire: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: min(timeout / 4, .seconds(1)))
                if ContinuousClock.now - last.withLock({ $0 }) > timeout {
                    expire()
                    return
                }
            }
        }
    }
}

/// The bridge's listening socket, on the kernel's TCP stack. Not `NWListener`: on a Tailscale `utun` interface it
/// handed inbound connections to its user-space TCP stack (`channel-flow`), which dropped them ("TCP listener failed
/// to receive inbound connection within timeout, SYNs: 0") and the phone timed out.
final class RemoteSocketListener: Sendable {
    let port: UInt16
    private let source: Mutex<(any DispatchSourceRead)?>
    private static let queue = DispatchQueue(label: "dev.browserhub.remote.accept")

    /// Binds and listens. `accept` takes ownership of each connected socket.
    init(host: String, port: UInt16, accept: @escaping @Sendable (Int32) -> Void) throws {
        let descriptor = try Self.bind(host: host, port: port)
        do {
            self.port = try Self.localPort(descriptor)
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
        let readable = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.queue)
        readable.setEventHandler { Self.acceptPending(descriptor, accept) }
        readable.setCancelHandler {
            _ = Darwin.shutdown(descriptor, SHUT_RDWR)
            _ = Darwin.close(descriptor)
        }
        readable.activate()
        source = Mutex(readable)
    }

    deinit {
        cancel()
    }

    /// Stops accepting; the socket is shut down and closed on the listener's queue.
    func cancel() {
        source.withLock { source in
            source?.cancel()
            source = nil
        }
    }

    private static func bind(host: String, port: UInt16) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_flags = AI_PASSIVE | AI_NUMERICSERV
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let address = list?.pointee else {
            throw POSIXError(.EADDRNOTAVAIL)
        }
        defer { freeaddrinfo(list) }
        let descriptor = Darwin.socket(address.ai_family, SOCK_STREAM, IPPROTO_TCP)
        try RemoteSocket.check(descriptor)
        do {
            try RemoteSocket.check(fcntl(descriptor, F_SETFD, FD_CLOEXEC))
            try RemoteSocket.enable(descriptor, SOL_SOCKET, SO_REUSEADDR)
            try RemoteSocket.enable(descriptor, SOL_SOCKET, SO_NOSIGPIPE)
            try RemoteSocket.check(Darwin.bind(descriptor, address.ai_addr, address.ai_addrlen))
            try RemoteSocket.check(Darwin.listen(descriptor, SOMAXCONN))
            try RemoteSocket.check(fcntl(descriptor, F_SETFL, O_NONBLOCK))
        } catch {
            _ = Darwin.close(descriptor)
            throw error
        }
        return descriptor
    }

    /// The bound port; `sin_port` and `sin6_port` share their offset after `sa_len` and `sa_family`.
    private static func localPort(_ descriptor: Int32) throws -> UInt16 {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        try withUnsafeMutablePointer(to: &storage) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                try RemoteSocket.check(getsockname(descriptor, address, &length))
            }
        }
        return withUnsafeBytes(of: storage) { UInt16(bigEndian: $0.load(fromByteOffset: 2, as: UInt16.self)) }
    }

    /// Accepts every pending connection; stops at `EAGAIN` or when the listener closed.
    private static func acceptPending(_ listener: Int32, _ accept: @Sendable (Int32) -> Void) {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            if client >= 0 {
                if (try? RemoteSocket.prepareAccepted(client)) != nil {
                    accept(client)
                } else {
                    _ = Darwin.close(client)
                }
            } else if errno != EINTR, errno != ECONNABORTED {
                return
            }
        }
    }
}
