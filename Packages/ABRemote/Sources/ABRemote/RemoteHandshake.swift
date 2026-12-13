public import CryptoKit
public import Foundation

// The per-connection handshake is SIGMA: ephemeral P-256 ECDH for fresh keys, and a signature plus a MAC from each
// side for identity.
//
//   phone -> Mac   RemoteAuthClientHello   version, deviceID, ephemeral key, nonce
//   Mac -> phone   RemoteAuthServerHello   ephemeral key, nonce, signature, MAC
//   phone -> Mac   RemoteAuthClientFinish  signature, MAC
//
// Both signatures cover the hash of one transcript: both ephemeral keys, both nonces, the device ID and both
// long-term signing keys. The Mac signs with the key the phone pinned from the QR code; the phone signs with the
// key the Mac stored in `RemoteDeviceRegistry`. The MAC keys and the two session keys come from the ECDH secret
// by HKDF-SHA256 with the transcript hash as salt, so each MAC proves that the signer holds the session secret.

/// Phone to Mac. `ephemeralKey` is an x963 P-256 public key and `nonce` is 32 random bytes.
public struct RemoteAuthClientHello: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var deviceID: UUID
    public var ephemeralKey: Data
    public var nonce: Data

    public init(version: Int = Self.currentVersion, deviceID: UUID, ephemeralKey: Data, nonce: Data) {
        self.version = version
        self.deviceID = deviceID
        self.ephemeralKey = ephemeralKey
        self.nonce = nonce
    }
}

/// Mac to phone. `signature` is a raw 64-byte ECDSA signature and `mac` is HMAC-SHA256.
public struct RemoteAuthServerHello: Codable, Sendable, Equatable {
    public var ephemeralKey: Data
    public var nonce: Data
    public var signature: Data
    public var mac: Data

    public init(ephemeralKey: Data, nonce: Data, signature: Data, mac: Data) {
        self.ephemeralKey = ephemeralKey
        self.nonce = nonce
        self.signature = signature
        self.mac = mac
    }
}

/// Phone to Mac. Same encodings as ``RemoteAuthServerHello``.
public struct RemoteAuthClientFinish: Codable, Sendable, Equatable {
    public var signature: Data
    public var mac: Data

    public init(signature: Data, mac: Data) {
        self.signature = signature
        self.mac = mac
    }
}

/// Signs the bytes with a long-term P-256 key. A closure, so the key can stay in the Keychain or the Secure
/// Enclave: `{ try key.signature(for: $0) }`.
public typealias RemoteSigner = (Data) throws -> P256.Signing.ECDSASignature

/// The phone's side of one connection handshake. Send ``hello``, then pass the Mac's answer to
/// ``receive(_:sign:)``. A value serves one handshake.
public struct RemoteHandshakeClient: Sendable {
    public let hello: RemoteAuthClientHello
    private let ephemeral: P256.KeyAgreement.PrivateKey
    private let deviceSigningKey: Data
    private let pinnedMacSigningKey: Data
    private var finished = false

    /// - Parameters:
    ///   - deviceSigningKey: This phone's x963 public signing key, as sent in pairing.
    ///   - pinnedMacSigningKey: The Mac's x963 public signing key from the pairing offer.
    public init(deviceID: UUID, deviceSigningKey: Data, pinnedMacSigningKey: Data) throws {
        guard RemoteCrypto.isValidSigningKey(deviceSigningKey), RemoteCrypto.isValidSigningKey(pinnedMacSigningKey)
        else { throw RemoteCryptoError.invalidPublicKey }
        let key = P256.KeyAgreement.PrivateKey()
        self.ephemeral = key
        self.deviceSigningKey = deviceSigningKey
        self.pinnedMacSigningKey = pinnedMacSigningKey
        self.hello = RemoteAuthClientHello(
            deviceID: deviceID,
            ephemeralKey: key.publicKey.x963Representation,
            nonce: RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength)
        )
    }

    /// Verifies the Mac against the pinned key and returns the message to send and the session cipher.
    public mutating func receive(
        _ serverHello: RemoteAuthServerHello,
        sign: RemoteSigner
    ) throws -> (finish: RemoteAuthClientFinish, cipher: RemoteSessionCipher) {
        guard !finished else { throw RemoteCryptoError.invalidState }
        finished = true
        let exchange = RemoteHandshakeExchange(
            clientHello: hello,
            serverEphemeralKey: serverHello.ephemeralKey,
            serverNonce: serverHello.nonce,
            macSigningKey: pinnedMacSigningKey,
            deviceSigningKey: deviceSigningKey
        )
        let keys = try RemoteHandshakeKeys(exchange, ephemeral: ephemeral, peerKey: serverHello.ephemeralKey)
        try keys.verify(
            signature: serverHello.signature, mac: serverHello.mac, from: .server, signingKey: pinnedMacSigningKey)
        let finish = RemoteAuthClientFinish(
            signature: try sign(keys.signingInput(for: .client)).rawRepresentation,
            mac: keys.mac(for: .client)
        )
        return (finish, keys.cipher(for: .client))
    }
}

/// The Mac's side of one connection handshake: ``receive(_:registry:sign:)`` for the hello, then
/// ``receive(_:)`` for the finish. A value serves one handshake, and any failure ends it.
public struct RemoteHandshakeServer: Sendable {
    private enum State: Sendable {
        case awaitingClientHello
        case awaitingClientFinish(device: PairedMobileDevice, keys: RemoteHandshakeKeys)
        case finished
    }

    private let macSigningKey: Data
    private var state = State.awaitingClientHello

    /// - Parameter macSigningKey: This Mac's x963 public signing key, as shown in the pairing offer.
    public init(macSigningKey: Data) throws {
        guard RemoteCrypto.isValidSigningKey(macSigningKey) else { throw RemoteCryptoError.invalidPublicKey }
        self.macSigningKey = macSigningKey
    }

    /// Looks the phone up in the registry and answers. An unknown or revoked device is refused before any
    /// signature is made.
    public mutating func receive(
        _ clientHello: RemoteAuthClientHello,
        registry: RemoteDeviceRegistry,
        sign: RemoteSigner
    ) throws -> RemoteAuthServerHello {
        guard case .awaitingClientHello = state else {
            state = .finished
            throw RemoteCryptoError.invalidState
        }
        state = .finished
        guard clientHello.version == RemoteAuthClientHello.currentVersion else {
            throw RemoteCryptoError.unsupportedVersion(clientHello.version)
        }
        guard let device = registry.device(id: clientHello.deviceID) else {
            throw RemoteCryptoError.unknownDevice(clientHello.deviceID)
        }
        guard !device.revoked else { throw RemoteCryptoError.revokedDevice(device.id) }
        guard RemoteCrypto.isValidSigningKey(device.signingKey) else { throw RemoteCryptoError.invalidPublicKey }

        let ephemeral = P256.KeyAgreement.PrivateKey()
        let exchange = RemoteHandshakeExchange(
            clientHello: clientHello,
            serverEphemeralKey: ephemeral.publicKey.x963Representation,
            serverNonce: RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength),
            macSigningKey: macSigningKey,
            deviceSigningKey: device.signingKey
        )
        let keys = try RemoteHandshakeKeys(exchange, ephemeral: ephemeral, peerKey: clientHello.ephemeralKey)
        let serverHello = RemoteAuthServerHello(
            ephemeralKey: exchange.serverEphemeralKey,
            nonce: exchange.serverNonce,
            signature: try sign(keys.signingInput(for: .server)).rawRepresentation,
            mac: keys.mac(for: .server)
        )
        state = .awaitingClientFinish(device: device, keys: keys)
        return serverHello
    }

    /// Verifies the phone against its registered key and returns the device and the session cipher.
    public mutating func receive(
        _ finish: RemoteAuthClientFinish
    ) throws -> (device: PairedMobileDevice, cipher: RemoteSessionCipher) {
        guard case let .awaitingClientFinish(device, keys) = state else {
            state = .finished
            throw RemoteCryptoError.invalidState
        }
        state = .finished
        try keys.verify(signature: finish.signature, mac: finish.mac, from: .client, signingKey: device.signingKey)
        return (device, keys.cipher(for: .server))
    }
}

/// Everything both sides must agree on before they trust the session keys.
private struct RemoteHandshakeExchange {
    var clientHello: RemoteAuthClientHello
    var serverEphemeralKey: Data
    var serverNonce: Data
    var macSigningKey: Data
    var deviceSigningKey: Data

    var transcriptHash: Data {
        var transcript = RemoteTranscript(label: "bh-remote-auth-v1")
        transcript.append(Int64(clientHello.version))
        transcript.append(clientHello.deviceID)
        transcript.append(clientHello.ephemeralKey)
        transcript.append(clientHello.nonce)
        transcript.append(serverEphemeralKey)
        transcript.append(serverNonce)
        transcript.append(macSigningKey)
        transcript.append(deviceSigningKey)
        return Data(SHA256.hash(data: transcript.data))
    }
}

/// The keys of one handshake, derived from the ECDH secret and bound to the transcript hash.
private struct RemoteHandshakeKeys: Sendable {
    private let transcriptHash: Data
    private let clientMACKey: SymmetricKey
    private let serverMACKey: SymmetricKey
    private let clientToServerKey: SymmetricKey
    private let serverToClientKey: SymmetricKey

    init(_ exchange: RemoteHandshakeExchange, ephemeral: P256.KeyAgreement.PrivateKey, peerKey: Data) throws {
        guard exchange.clientHello.nonce.count == RemoteCrypto.nonceLength,
              exchange.serverNonce.count == RemoteCrypto.nonceLength
        else { throw RemoteCryptoError.invalidNonce }
        guard peerKey.count == RemoteCrypto.publicKeyLength,
              let peer = try? P256.KeyAgreement.PublicKey(x963Representation: peerKey),
              let secret = try? ephemeral.sharedSecretFromKeyAgreement(with: peer)
        else { throw RemoteCryptoError.invalidPublicKey }
        let hash = exchange.transcriptHash
        func derive(_ label: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(
                using: SHA256.self,
                salt: hash,
                sharedInfo: Data("bh-remote-auth-v1/\(label)".utf8),
                outputByteCount: 32
            )
        }
        transcriptHash = hash
        clientMACKey = derive("client-mac")
        serverMACKey = derive("server-mac")
        clientToServerKey = derive("client-to-server")
        serverToClientKey = derive("server-to-client")
    }

    /// What `role` signs: its own label, then the transcript hash.
    func signingInput(for role: RemoteRole) -> Data {
        Data("bh-remote-auth-v1/\(role.rawValue)-signature".utf8) + transcriptHash
    }

    func mac(for role: RemoteRole) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: transcriptHash, using: macKey(for: role)))
    }

    func verify(signature: Data, mac: Data, from role: RemoteRole, signingKey: Data) throws {
        guard let key = try? P256.Signing.PublicKey(x963Representation: signingKey),
              let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: signature),
              key.isValidSignature(parsed, for: signingInput(for: role))
        else { throw RemoteCryptoError.invalidSignature }
        guard HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: transcriptHash, using: macKey(for: role))
        else { throw RemoteCryptoError.invalidMAC }
    }

    func cipher(for role: RemoteRole) -> RemoteSessionCipher {
        RemoteSessionCipher(role: role, clientToServerKey: clientToServerKey, serverToClientKey: serverToClientKey)
    }

    private func macKey(for role: RemoteRole) -> SymmetricKey {
        role == .client ? clientMACKey : serverMACKey
    }
}
