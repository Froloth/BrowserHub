internal import ABRemote
internal import CryptoKit
internal import Foundation
internal import Network
internal import Synchronization

enum RemoteBridgeEvent: Sendable, Equatable {
    case paired(PairedMobileDevice)
    case connected(PairedMobileDevice)
    case disconnected(PairedMobileDevice)
}

struct RemoteBridgeConfiguration: Sendable {
    /// The address to listen on. Never `0.0.0.0` unless the owner passed it.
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

/// The TCP listener of `browserctl remote`: pairing (`0x01`…`0x04`) and authenticated sessions (`0x10`…`0x12`,
/// then AES-GCM frames) on one port.
final class RemoteBridgeServer: Sendable {
    struct State {
        var listener: NWListener?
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
        let parameters = NWParameters.tcp
        let port = configuration.port == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: configuration.port)
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(configuration.host), port: port ?? .any)
        let listener = try NWListener(using: parameters)
        let ready = RemoteOnce<UInt16>()
        let bound: UInt16
        do {
            bound = try await listen(listener, ready: ready)
        } catch {
            listener.cancel()
            throw error
        }
        state.withLock { $0.listener = listener }
        return bound
    }

    private func listen(_ listener: NWListener, ready: RemoteOnce<UInt16>) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            ready.set(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: ready.resume(.success(listener.port?.rawValue ?? 0))
                case .failed(let error), .waiting(let error): ready.resume(.failure(error))
                case .cancelled: ready.resume(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: Self.queue)
        }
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

    private func accept(_ connection: NWConnection) {
        let stream = RemoteFrameStream(connection)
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
            log("refused a connection: \(failure.code)")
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

/// A continuation that is resumed at most once, from any thread.
final class RemoteOnce<Value: Sendable>: Sendable {
    private let continuation = Mutex<CheckedContinuation<Value, any Error>?>(nil)

    func set(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation.withLock { $0 = continuation }
    }

    func resume(_ result: Result<Value, any Error>) {
        let pending = continuation.withLock { stored in
            let pending = stored
            stored = nil
            return pending
        }
        pending?.resume(with: result)
    }
}
