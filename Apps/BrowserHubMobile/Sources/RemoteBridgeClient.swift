import ABRemote
import Foundation
import Network
import UIKit

enum BridgeError: LocalizedError {
    case expired, invalidLink, offline, unexpected, rejected(String, String)

    var errorDescription: String? {
        switch self {
        case .expired: "페어링 시간이 지났습니다. Mac에서 새 QR 코드를 만드세요."
        case .invalidLink: "BrowserHub 페어링 링크를 확인하세요."
        case .offline: "Mac에 연결할 수 없습니다. Tailscale 또는 로컬 네트워크와 Mac의 BrowserHub를 확인하세요."
        case .unexpected: "Mac의 응답을 확인할 수 없습니다."
        case let .rejected(code, message): "\(message) (\(code))"
        }
    }
}

private struct Rejection: Decodable {
    let code: String
    let message: String
}

private struct Receipt: Decodable {
    let ok: Bool
    let macName: String
}

// One reader per socket. Keep the codec across the transition to encrypted frames.
@MainActor
private final class FramedConnection {
    let socket: NWConnection
    private var codec = RemoteFrameCodec()

    init(host: String, port: NWEndpoint.Port) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        socket = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: nil, tcp: tcp))
        socket.start(queue: .global(qos: .userInitiated))
    }

    func send(_ payload: Data) throws {
        try Task.checkCancellation()
        socket.send(content: try RemoteFrameCodec.frame(payload), completion: .contentProcessed { [socket] error in
            if error != nil { socket.cancel() }
        })
    }

    func send(_ tag: UInt8, _ body: some Encodable) throws {
        try send(Data([tag]) + RemoteWireCoder.encode(body))
    }

    func read(timeout: Duration = .seconds(35)) async throws -> Data {
        let deadline = Task { [socket] in
            try await Task.sleep(for: timeout)
            socket.cancel()
        }
        defer { deadline.cancel() }
        while true {
            try Task.checkCancellation()
            if let frame = try codec.nextFrame() { return frame }
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                socket.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, _ in
                    guard let data, !data.isEmpty else {
                        continuation.resume(throwing: BridgeError.offline)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            codec.append(chunk)
        }
    }

    func reply<T: Decodable>(_ tag: UInt8, timeout: Duration) async throws -> T {
        let frame = try await read(timeout: timeout)
        if frame.first == 0x7F {
            let error = try RemoteWireCoder.decode(Rejection.self, from: frame.dropFirst())
            throw BridgeError.rejected(error.code, error.message)
        }
        guard frame.first == tag else { throw BridgeError.unexpected }
        return try RemoteWireCoder.decode(T.self, from: frame.dropFirst())
    }
}

@MainActor
final class RemoteBridgeClient {
    private var connection: FramedConnection?
    private var pending: (host: PairedMacHost, proof: RemotePairComplete, expiresAt: Date)?
    private var cipher: RemoteSessionCipher?
    private(set) var address = ""

    func close() {
        connection?.socket.cancel()
        connection = nil
        pending = nil
        cipher = nil
    }

    private func exchange<T: Decodable>(
        hosts: [String], port: UInt16, tag: UInt8, hello: some Encodable
    ) async throws -> T {
        guard port != 0, let endpoint = NWEndpoint.Port(rawValue: port) else { throw BridgeError.invalidLink }
        for host in hosts {
            try Task.checkCancellation()
            let stream = FramedConnection(host: host, port: endpoint)
            connection = stream
            do {
                try stream.send(tag, hello)
                let response: T = try await stream.reply(tag + 1, timeout: .seconds(7))
                address = host
                return response
            } catch BridgeError.offline {
                close()
            }
        }
        throw BridgeError.offline
    }

    func startPairing(offer: RemotePairingOffer) async throws -> String {
        try offer.validate()
        guard !offer.isExpired() else { throw BridgeError.expired }
        let identity = try DeviceIdentityStore.current()
        let keys = try identity.exchange(with: offer.macKeyAgreementKey)
        let hello = try RemotePairHello(
            offerID: offer.offerID, deviceID: identity.id, deviceName: RemoteDeviceName.sanitized(UIDevice.current.name),
            signingKey: identity.signingKey, keyAgreementKey: keys.publicKey,
            nonce: RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength)
        )
        let challenge: RemotePairChallenge = try await exchange(
            hosts: offer.hosts, port: offer.port, tag: 0x01, hello: hello)
        func transcript(_ step: RemotePairingStep) -> Data {
            RemoteCrypto.pairingTranscript(step, offer: offer, hello: hello, macNonce: challenge.nonce)
        }
        guard challenge.nonce.count == RemoteCrypto.nonceLength,
              RemoteCrypto.verifyPairingMAC(challenge.mac, secret: offer.pairingSecret, transcript: transcript(.challenge))
        else { throw RemoteCryptoError.invalidMAC }
        guard !offer.isExpired() else { throw BridgeError.expired }
        let host = PairedMacHost(macName: offer.macName, hosts: offer.hosts, port: offer.port,
                                 pinnedMacSigningKey: offer.macSigningKey,
                                 macKeyAgreementKey: offer.macKeyAgreementKey, pairedAt: .now)
        let proof = RemotePairComplete(mac: RemoteCrypto.pairingMAC(
            secret: offer.pairingSecret, transcript: transcript(.complete)))
        pending = (host, proof, offer.expiresAt)
        return RemoteCrypto.sasCode(sharedSecret: keys.secret, transcript: transcript(.sas))
    }

    func confirmPairing() async throws -> PairedMacHost {
        guard let pending, let connection else { throw BridgeError.unexpected }
        self.pending = nil
        guard pending.expiresAt > .now else { throw BridgeError.expired }
        try await authenticateUser(reason: "\(pending.host.macName)과 페어링합니다.")
        guard pending.expiresAt > .now else { throw BridgeError.expired }
        try connection.send(0x03, pending.proof)
        let receipt: Receipt = try await connection.reply(0x04, timeout: .seconds(60))
        guard receipt.ok, !RemoteDeviceName.sanitized(receipt.macName).isEmpty else { throw BridgeError.unexpected }
        var host = pending.host
        // The receipt is plaintext. Keep the name that the user reviewed.
        host.pairedAt = .now
        try PairedHostStore.save(host)
        close()
        return host
    }

    func connect(host: PairedMacHost) async throws {
        let identity = try DeviceIdentityStore.current()
        var handshake = try RemoteHandshakeClient(deviceID: identity.id, deviceSigningKey: identity.signingKey,
                                                  pinnedMacSigningKey: host.pinnedMacSigningKey)
        let server: RemoteAuthServerHello = try await exchange(
            hosts: host.hosts, port: host.port, tag: 0x10, hello: handshake.hello)
        let result = try handshake.receive(server, sign: identity.sign)
        guard let connection else { throw BridgeError.offline }
        try connection.send(0x12, result.finish)
        cipher = result.cipher
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        try send(.hello(deviceID: identity.id, appVersion: version))
        try send(.listHandoffs)
    }

    // Seal and enqueue synchronously to preserve input order and the AES-GCM counter.
    func send(_ message: RemoteClientMessage) throws {
        guard let connection, let counter = cipher?.sendCounter else { throw BridgeError.offline }
        guard counter < UInt64.max else { throw RemoteCryptoError.counterExhausted }
        let envelope = RemoteClientEnvelope(seq: counter + 1, message: message)
        guard let payload = try cipher?.seal(RemoteWireCoder.encode(envelope)) else { throw BridgeError.offline }
        try connection.send(payload)
    }

    func receive() async throws -> RemoteServerMessage {
        guard let connection else { throw BridgeError.offline }
        let frame = try await connection.read()
        guard let plaintext = try cipher?.open(frame) else { throw BridgeError.offline }
        let message = try await decodeMessage(plaintext)
        if case let .frame(sequence, _, _, _, _) = message { try send(.frameAck(sequence: sequence)) }
        return message
    }
}

private func decodeMessage(_ bytes: Data) async throws -> RemoteServerMessage {
    try RemoteWireCoder.decode(RemoteServerMessage.self, from: bytes)
}
