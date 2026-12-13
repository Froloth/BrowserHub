internal import ABRemote
internal import Foundation
internal import Network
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

/// Length-prefixed frames (``RemoteFrameCodec``) over one TCP connection. One task receives at a time; frames are
/// sent in the order of the calls to ``send(_:completion:)``.
final class RemoteFrameStream: Sendable {
    let connection: NWConnection
    private let codec = Mutex(RemoteFrameCodec())
    private static let queue = DispatchQueue(label: "dev.browserhub.remote.connection")

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.start(queue: Self.queue)
    }

    func cancel() {
        connection.cancel()
    }

    /// The next frame, or nil when the peer closed the connection.
    func receiveFrame() async throws -> Data? {
        while true {
            if let frame = try codec.withLock({ try $0.nextFrame() }) { return frame }
            guard let chunk = try await receiveChunk() else { return nil }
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
        connection.send(content: framed, completion: .contentProcessed { completion($0) })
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

    private func receiveChunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: isComplete ? nil : Data())
                }
            }
        }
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
