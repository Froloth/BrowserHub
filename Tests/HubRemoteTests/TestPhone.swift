import ABRemote
import CryptoKit
import Foundation
@testable import HubRemote
import Network
import Synchronization
import Testing

/// A BrowserHubMobile stand-in that speaks the wire protocol from the phone's side.
struct TestPhone: Sendable {
    let deviceID = UUID()
    let name: String
    let signingKey = P256.Signing.PrivateKey()
    let keyAgreementKey = P256.KeyAgreement.PrivateKey()

    init(name: String = "Test iPhone") {
        self.name = name
    }

    /// The registry entry a completed pairing stores.
    var device: PairedMobileDevice {
        PairedMobileDevice(
            id: deviceID, name: name, signingKey: signingKey.publicKey.x963Representation,
            keyAgreementKey: keyAgreementKey.publicKey.x963Representation, pairedAt: Date())
    }

    func connect(port: UInt16) throws -> RemoteFrameStream {
        let endpoint = try #require(NWEndpoint.Port(rawValue: port))
        let connection = NWConnection(host: "127.0.0.1", port: endpoint, using: .tcp)
        let stream = RemoteFrameStream(PhoneConnection(connection: connection))
        stream.start()
        return stream
    }

    func hello(for offer: RemotePairingOffer) -> RemotePairHello {
        RemotePairHello(
            offerID: offer.offerID, deviceID: deviceID, deviceName: name,
            signingKey: signingKey.publicKey.x963Representation,
            keyAgreementKey: keyAgreementKey.publicKey.x963Representation,
            nonce: RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength))
    }

    /// The phone's half of pairing: checks the Mac's proof, computes the code, proves the secret. Returns the code
    /// and the Mac's final frame, which is `0x04` on success and `0x7F` otherwise.
    func pair(
        _ offer: RemotePairingOffer, port: UInt16, secret: Data? = nil
    ) async throws -> (sas: String, done: Data) {
        try await pair(offer, over: try connect(port: port), secret: secret)
    }

    /// ``pair(_:port:secret:)`` over a stream that is already connected, such as one end of a socket pair.
    func pair(
        _ offer: RemotePairingOffer, over stream: RemoteFrameStream, secret: Data? = nil
    ) async throws -> (sas: String, done: Data) {
        defer { stream.cancel() }
        let hello = hello(for: offer)
        try await stream.sendTagged(.pairHello, hello)
        let challenge = try await stream.receiveTagged(.pairChallenge, as: RemotePairChallenge.self)
        let challengeTranscript = RemoteCrypto.pairingTranscript(
            .challenge, offer: offer, hello: hello, macNonce: challenge.nonce)
        #expect(RemoteCrypto.verifyPairingMAC(
            challenge.mac, secret: offer.pairingSecret, transcript: challengeTranscript))
        let macKey = try P256.KeyAgreement.PublicKey(x963Representation: offer.macKeyAgreementKey)
        let sas = RemoteCrypto.sasCode(
            sharedSecret: try keyAgreementKey.sharedSecretFromKeyAgreement(with: macKey),
            transcript: RemoteCrypto.pairingTranscript(.sas, offer: offer, hello: hello, macNonce: challenge.nonce))
        let completeTranscript = RemoteCrypto.pairingTranscript(
            .complete, offer: offer, hello: hello, macNonce: challenge.nonce)
        let complete = RemotePairComplete(
            mac: RemoteCrypto.pairingMAC(secret: secret ?? offer.pairingSecret, transcript: completeTranscript))
        try await stream.sendTagged(.pairComplete, complete)
        return (sas, try await Self.frame(from: stream))
    }

    /// The SIGMA handshake against the pinned Mac key, then the encrypted channel.
    func authenticate(port: UInt16, macSigningKey: Data) async throws -> PhoneSession {
        let stream = try connect(port: port)
        var handshake = try RemoteHandshakeClient(
            deviceID: deviceID, deviceSigningKey: signingKey.publicKey.x963Representation,
            pinnedMacSigningKey: macSigningKey)
        try await stream.sendTagged(.authHello, handshake.hello)
        let serverHello = try await stream.receiveTagged(.authServerHello, as: RemoteAuthServerHello.self)
        let key = signingKey
        let answer = try handshake.receive(serverHello) { try key.signature(for: $0) }
        try await stream.sendTagged(.authFinish, answer.finish)
        return PhoneSession(stream: stream, cipher: answer.cipher)
    }

    /// The first frame of a fresh connection that sends `hello` with `tag`.
    func firstAnswer(port: UInt16, tag: RemoteWireTag, _ hello: some Encodable) async throws -> Data {
        let stream = try connect(port: port)
        defer { stream.cancel() }
        try await stream.sendTagged(tag, hello)
        return try await Self.frame(from: stream)
    }

    static func frame(from stream: RemoteFrameStream) async throws -> Data {
        try #require(try await withDeadline(stream) { try await stream.receiveFrame() })
    }

    static func failure(in frame: Data) throws -> RemoteWireFailure {
        #expect(frame.first == RemoteWireTag.failure.rawValue)
        return try RemoteWireCoder.decode(RemoteWireFailure.self, from: Data(frame.dropFirst()))
    }
}

/// The phone's end of an authenticated connection.
final class PhoneSession: Sendable {
    let stream: RemoteFrameStream
    let channel: RemoteSecureChannel<RemoteClientEnvelope, RemoteServerMessage>
    private let nextSeq = Mutex<UInt64>(0)
    private let messages = Mutex<[RemoteServerMessage]>([])

    /// Every message received so far.
    var received: [RemoteServerMessage] { messages.withLock { $0 } }

    init(stream: RemoteFrameStream, cipher: RemoteSessionCipher) {
        self.stream = stream
        self.channel = RemoteSecureChannel(cipher: cipher, stream: stream)
    }

    /// Sends a message and returns its sequence number.
    @discardableResult
    func send(_ message: RemoteClientMessage) async throws -> UInt64 {
        let seq = nextSeq.withLock { value in
            value += 1
            return value
        }
        try await channel.send(RemoteClientEnvelope(seq: seq, message: message))
        return seq
    }

    /// Reads messages until `match` returns a value; others are skipped. Fails after five seconds.
    func expect<Value: Sendable>(
        _ what: String, _ match: @Sendable (RemoteServerMessage) -> Value?
    ) async throws -> Value {
        while true {
            guard let message = try await withDeadline(stream, { try await self.channel.receive() }) else {
                throw TestTimeout(what: "\(what): the Mac closed the connection")
            }
            messages.withLock { $0.append(message) }
            if let value = match(message) { return value }
        }
    }

    func close() {
        stream.cancel()
    }
}

/// Runs `body` and cancels the connection when it takes more than five seconds, so a test fails instead of
/// hanging.
func withDeadline<Value: Sendable>(
    _ stream: RemoteFrameStream, _ body: () async throws -> Value
) async throws -> Value {
    let timer = Task {
        try? await Task.sleep(for: .seconds(5))
        if !Task.isCancelled { stream.cancel() }
    }
    defer { timer.cancel() }
    return try await body()
}

/// The phone's TCP connection, on `NWConnection` as in BrowserHubMobile, so the tests cover an `NWConnection`
/// client against the bridge's POSIX socket.
struct PhoneConnection: RemoteByteTransport {
    let connection: NWConnection
    private static let queue = DispatchQueue(label: "dev.browserhub.remote.test-phone")

    func start() {
        connection.start(queue: Self.queue)
    }

    func cancel() {
        connection.cancel()
    }

    func receive() async throws -> Data? {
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

    func send(_ bytes: Data, completion: @escaping @Sendable ((any Error)?) -> Void) {
        connection.send(content: bytes, completion: .contentProcessed { completion($0) })
    }
}
