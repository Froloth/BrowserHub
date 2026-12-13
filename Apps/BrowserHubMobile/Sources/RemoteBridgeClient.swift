import ABRemote
import Foundation
import Network
import Swiftail
import SwiftailBase
import UIKit

enum BridgeError: LocalizedError {
    case expired, invalidLink, needsLogin, tailnetLocked(String?), tailnetFailed(String), offline, unexpected
    case rejected(String, String)

    var errorDescription: String? {
        switch self {
        case .expired: "페어링 시간이 지났습니다. Mac에서 새 QR 코드를 만드세요."
        case .invalidLink: "BrowserHub 페어링 링크를 확인하세요."
        case .needsLogin: "Swiftail Tailnet 로그인이 필요합니다. 상단 'Tailnet 로그인' 버튼을 눌러 한 번만 로그인하세요."
        case .tailnetLocked(let key):
            if let key {
                "이 기기가 Tailnet Lock에 잠겨 있습니다. 서명 노드에서 승인해 주세요 (\(key.prefix(24))…)."
            } else {
                "이 기기가 Tailnet Lock에 잠겨 있습니다. 서명 노드에서 이 기기를 승인해 주세요."
            }
        case .tailnetFailed(let detail): "Swiftail로 Mac에 연결하지 못했습니다 (\(detail))."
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

@MainActor
private protocol FramedStream {
    func read() async throws -> Data
    func write(_ data: Data) throws
    func close()
}

@MainActor
private final class TailnetFramedStream: FramedStream {
    private let connection: TailnetConnection
    private let writes: AsyncStream<Data>.Continuation
    private let writer: Task<Void, Never>

    init(_ connection: TailnetConnection) {
        self.connection = connection
        // Swiftail allows a single writer. Drain frames in AES-GCM counter order.
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(256))
        writes = continuation
        writer = Task {
            do {
                for await data in stream {
                    try Task.checkCancellation()
                    try await connection.write(Array(data))
                }
            } catch {
                continuation.finish()
                await connection.close()
            }
        }
    }

    func read() async throws -> Data {
        guard let bytes = try? await connection.read(upTo: 65_536), !bytes.isEmpty else {
            throw BridgeError.offline
        }
        return Data(bytes)
    }

    func write(_ data: Data) throws {
        // A dropped frame would desynchronize every subsequent counter.
        guard case .enqueued = writes.yield(data) else {
            close()
            throw BridgeError.offline
        }
    }

    func close() {
        writes.finish()
        writer.cancel()
        Task { [connection] in await connection.close() }
    }
}

@MainActor
private final class DirectFramedStream: FramedStream {
    private let socket: NWConnection

    private static let localNetworks = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8",
        "::1/128", "fe80::/10", "fc00::/7"
    ].compactMap(IPPrefix.init)

    static func isLocal(_ host: String) -> Bool {
        guard let ip = SwiftailBase.IPAddress(host),
              IPPrefix("fd7a:115c:a1e0::/48")?.contains(ip) != true else { return false }
        return localNetworks.contains { $0.contains(ip) }
    }

    init(host: String, port: NWEndpoint.Port) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        socket = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: nil, tcp: tcp))
        socket.start(queue: .global(qos: .userInitiated))
    }

    func read() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            socket.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, _ in
                guard let data, !data.isEmpty else {
                    continuation.resume(throwing: BridgeError.offline)
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }

    func write(_ data: Data) {
        socket.send(content: data, completion: .contentProcessed { [socket] error in
            if error != nil { socket.cancel() }
        })
    }

    func close() { socket.cancel() }
}

// One reader per socket. Keep the codec across the transition to encrypted frames.
@MainActor
private final class FramedConnection {
    let stream: any FramedStream
    private var codec = RemoteFrameCodec()

    init(_ stream: any FramedStream) { self.stream = stream }

    func send(_ payload: Data) throws {
        try Task.checkCancellation()
        try stream.write(RemoteFrameCodec.frame(payload))
    }

    func send(_ tag: UInt8, _ body: some Encodable) throws {
        try send(Data([tag]) + RemoteWireCoder.encode(body))
    }

    func read(timeout: Duration = .seconds(35)) async throws -> Data {
        let deadline = Task { [stream] in
            try await Task.sleep(for: timeout)
            stream.close()
        }
        defer { deadline.cancel() }
        while true {
            try Task.checkCancellation()
            if let frame = try codec.nextFrame() { return frame }
            let chunk = try await stream.read()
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
    private let tailnet: SwiftailNodeManager
    private var connection: FramedConnection?
    private var pending: (host: PairedMacHost, proof: RemotePairComplete, expiresAt: Date)?
    private var cipher: RemoteSessionCipher?
    private(set) var address = ""

    init(tailnet: SwiftailNodeManager) { self.tailnet = tailnet }

    func close() {
        connection?.stream.close()
        connection = nil
        pending = nil
        cipher = nil
    }

    private func exchange<T: Decodable>(
        hosts: [String], port: UInt16, tag: UInt8, hello: some Encodable
    ) async throws -> T {
        guard port != 0, let endpoint = NWEndpoint.Port(rawValue: port) else { throw BridgeError.invalidLink }
        func attempt(_ stream: any FramedStream, host: String) async throws -> T? {
            let framed = FramedConnection(stream)
            connection = framed
            do {
                try framed.send(tag, hello)
                let response: T = try await framed.reply(tag + 1, timeout: .seconds(7))
                address = host
                return response
            } catch BridgeError.offline {
                close()
                return nil
            } catch {
                close()
                throw error
            }
        }

        var lastTailnetError: Error?

        func tryTailnet() async throws -> T? {
            if tailnet.isLockedOut {
                throw BridgeError.tailnetLocked(tailnet.lockedOutNodeKey)
            }
            for host in hosts {
                try Task.checkCancellation()
                let peer: TailnetConnection
                do {
                    peer = try await tailnet.connect(to: host, port: port)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as BridgeError {
                    if case .tailnetLocked = error { throw error }
                    lastTailnetError = error
                    continue
                } catch {
                    lastTailnetError = BridgeError.tailnetFailed(String(describing: error))
                    continue
                }
                if let reply = try await attempt(TailnetFramedStream(peer), host: host) { return reply }
            }
            return nil
        }

        var triedTailnet = false
        for host in hosts {
            // Login may finish while a direct connection is pending.
            if !triedTailnet && tailnet.isRunning {
                triedTailnet = true
                if let reply = try await tryTailnet() { return reply }
            }
            guard !tailnet.isRunning || DirectFramedStream.isLocal(host) else { continue }
            try Task.checkCancellation()
            if let reply = try await attempt(DirectFramedStream(host: host, port: endpoint), host: host) {
                return reply
            }
        }
        try Task.checkCancellation()
        if !triedTailnet && tailnet.isRunning, let reply = try await tryTailnet() { return reply }
        if case .needsLogin = tailnet.state { throw BridgeError.needsLogin }
        if tailnet.isLockedOut { throw BridgeError.tailnetLocked(tailnet.lockedOutNodeKey) }
        if let lastTailnetError { throw lastTailnetError }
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
