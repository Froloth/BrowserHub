public import CryptoKit
public import Foundation

public enum RemoteCryptoError: Error, Equatable, Sendable {
    case invalidPublicKey
    case invalidNonce
    case unsupportedVersion(Int)
    case unknownDevice(UUID)
    case revokedDevice(UUID)
    case invalidSignature
    case invalidMAC
    /// A handshake step was called out of order or a second time.
    case invalidState
    case malformedCiphertext
    case counterMismatch(expected: UInt64, received: UInt64)
    case authenticationFailed
    case counterExhausted
}

/// Which end of a connection a value belongs to. The phone is the client and the Mac is the server.
public enum RemoteRole: String, Sendable {
    case client
    case server
}

/// Which pairing value a transcript is for. Each step has its own label, so a code made for one step is never
/// valid for another.
public enum RemotePairingStep: String, Sendable {
    /// The Mac's proof in ``RemotePairChallenge``.
    case challenge
    /// The phone's proof in ``RemotePairComplete``.
    case complete
    /// The confirmation code both screens show.
    case sas
}

/// Phone to Mac, first pairing message. The keys are x963 P-256 public keys and `nonce` is 32 random bytes.
public struct RemotePairHello: Codable, Sendable, Equatable {
    public var offerID: UUID
    public var deviceID: UUID
    public var deviceName: String
    public var signingKey: Data
    public var keyAgreementKey: Data
    public var nonce: Data

    public init(
        offerID: UUID,
        deviceID: UUID,
        deviceName: String,
        signingKey: Data,
        keyAgreementKey: Data,
        nonce: Data
    ) {
        self.offerID = offerID
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.signingKey = signingKey
        self.keyAgreementKey = keyAgreementKey
        self.nonce = nonce
    }

    /// Validates the keys and the nonce and returns the registry entry for this phone, with a sanitized name.
    public func pairedDevice(pairedAt: Date) throws -> PairedMobileDevice {
        guard RemoteCrypto.isValidSigningKey(signingKey), RemoteCrypto.isValidKeyAgreementKey(keyAgreementKey)
        else { throw RemoteCryptoError.invalidPublicKey }
        guard nonce.count == RemoteCrypto.nonceLength else { throw RemoteCryptoError.invalidNonce }
        return PairedMobileDevice(
            id: deviceID,
            name: RemoteDeviceName.sanitized(deviceName),
            signingKey: signingKey,
            keyAgreementKey: keyAgreementKey,
            pairedAt: pairedAt
        )
    }
}

/// Mac to phone: the Mac's nonce and its proof that it knows the pairing secret.
public struct RemotePairChallenge: Codable, Sendable, Equatable {
    public var nonce: Data
    public var mac: Data

    public init(nonce: Data, mac: Data) {
        self.nonce = nonce
        self.mac = mac
    }
}

/// Phone to Mac: the phone's proof that it knows the pairing secret.
public struct RemotePairComplete: Codable, Sendable, Equatable {
    public var mac: Data

    public init(mac: Data) {
        self.mac = mac
    }
}

/// The primitives of pairing. Pairing runs once per phone, in the clear, on the port of the offer:
///
/// 1. The phone decodes the offer, checks ``RemotePairingOffer/isExpired(at:)`` and sends ``RemotePairHello``.
/// 2. The Mac matches `offerID` to a live offer, validates the hello with ``RemotePairHello/pairedDevice(pairedAt:)``
///    and sends ``RemotePairChallenge`` with a fresh nonce and `pairingMAC` over the `.challenge` transcript.
/// 3. The phone verifies that code, then sends ``RemotePairComplete`` with `pairingMAC` over the `.complete`
///    transcript.
/// 4. The Mac verifies that code. Both sides show `sasCode` over the `.sas` transcript, each from its own key
///    agreement private key and the other side's public key. The owner compares the codes before the Mac stores
///    the phone in ``RemoteDeviceRegistry``.
public enum RemoteCrypto {
    public static let nonceLength = 32
    public static let pairingSecretLength = 32
    /// The byte count of an uncompressed x963 P-256 public key.
    public static let publicKeyLength = 65

    /// Bytes from the system's cryptographic random generator.
    public static func randomBytes(count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<max(count, 0)).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// The canonical bytes both sides authenticate for one pairing step.
    public static func pairingTranscript(
        _ step: RemotePairingStep,
        offer: RemotePairingOffer,
        hello: RemotePairHello,
        macNonce: Data
    ) -> Data {
        var transcript = RemoteTranscript(label: "bh-remote-pair-v1/\(step.rawValue)")
        transcript.append(offer.offerID)
        transcript.append(offer.macSigningKey)
        transcript.append(offer.macKeyAgreementKey)
        transcript.append(hello.deviceID)
        transcript.append(hello.deviceName)
        transcript.append(hello.signingKey)
        transcript.append(hello.keyAgreementKey)
        transcript.append(hello.nonce)
        transcript.append(macNonce)
        return transcript.data
    }

    /// HMAC-SHA256 of the transcript under the pairing secret of the offer.
    public static func pairingMAC(secret: Data, transcript: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: transcript, using: SymmetricKey(data: secret)))
    }

    /// Compares in constant time.
    public static func verifyPairingMAC(_ mac: Data, secret: Data, transcript: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: transcript, using: SymmetricKey(data: secret))
    }

    /// The six-digit confirmation code, `000000` to `999999`: HKDF-SHA256 of the shared secret, salted with the
    /// transcript hash, reduced modulo one million.
    public static func sasCode(sharedSecret: SharedSecret, transcript: Data) -> String {
        let key = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(SHA256.hash(data: transcript)),
            sharedInfo: Data("bh-remote-sas-v1".utf8),
            outputByteCount: 8
        )
        let value = key.withUnsafeBytes { $0.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        let digits = String(value % 1_000_000)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// Lowercase hex SHA-256, as used for key fingerprints.
    public static func sha256Hex(_ data: Data) -> String {
        let digits = SHA256.hash(data: data).map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }
        return digits.joined()
    }

    static func isValidSigningKey(_ x963: Data) -> Bool {
        x963.count == publicKeyLength && (try? P256.Signing.PublicKey(x963Representation: x963)) != nil
    }

    static func isValidKeyAgreementKey(_ x963: Data) -> Bool {
        x963.count == publicKeyLength && (try? P256.KeyAgreement.PublicKey(x963Representation: x963)) != nil
    }
}

/// Canonical bytes for a MAC, a signature or a digest: a label, then each field behind an 8-byte big-endian
/// length. Two different field lists never give the same bytes.
struct RemoteTranscript {
    private(set) var data = Data()

    init(label: String) {
        append(label)
    }

    mutating func append(_ field: Data) {
        data.append(UInt64(field.count).bigEndianData)
        data.append(field)
    }

    mutating func append(_ field: String) {
        append(Data(field.utf8))
    }

    mutating func append(_ field: UUID) {
        append(withUnsafeBytes(of: field.uuid) { Data($0) })
    }

    mutating func append(_ field: Int64) {
        append(field.bigEndianData)
    }
}
