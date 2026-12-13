public import Foundation

/// The handoff request that one RemoteSudo approval covers.
///
/// The Mac passes ``hexDigest`` to both `authorize_action` and `consume_action`, so an approval is valid only for
/// this session, purpose, phone, nonce and expiry. A change in any field gives a different digest.
public struct RemoteSudoApprovalDigest: Sendable, Equatable {
    public static let version = "bh-handoff-v1"

    public var session: String
    public var purpose: String
    public var deviceID: UUID
    /// Lowercase hex SHA-256 of the phone's x963 signing key.
    public var deviceSigningKeySHA256: String
    public var nonce: Data
    public var expiresAtUnix: Int64

    public init(
        session: String,
        purpose: String,
        deviceID: UUID,
        deviceSigningKeySHA256: String,
        nonce: Data,
        expiresAtUnix: Int64
    ) {
        self.session = session
        self.purpose = purpose
        self.deviceID = deviceID
        self.deviceSigningKeySHA256 = deviceSigningKeySHA256
        self.nonce = nonce
        self.expiresAtUnix = expiresAtUnix
    }

    /// Binds the request to a paired phone. `expiresAt` is cut to whole seconds.
    public init(session: String, purpose: String, device: PairedMobileDevice, nonce: Data, expiresAt: Date) {
        self.init(
            session: session,
            purpose: purpose,
            deviceID: device.id,
            deviceSigningKeySHA256: RemoteCrypto.sha256Hex(device.signingKey),
            nonce: nonce,
            expiresAtUnix: Int64(exactly: expiresAt.timeIntervalSince1970.rounded(.down)) ?? 0
        )
    }

    /// The bytes that are hashed: the UTF-8 version label, then `session`, `purpose`, the 16 bytes of `deviceID`,
    /// `deviceSigningKeySHA256`, `nonce` and `expiresAtUnix` as 8 big-endian bytes. Each of the seven values
    /// follows its own 8-byte big-endian length.
    public var canonicalData: Data {
        var transcript = RemoteTranscript(label: Self.version)
        transcript.append(session)
        transcript.append(purpose)
        transcript.append(deviceID)
        transcript.append(deviceSigningKeySHA256)
        transcript.append(nonce)
        transcript.append(expiresAtUnix)
        return transcript.data
    }

    /// Lowercase hex SHA-256 of ``canonicalData``.
    public var hexDigest: String {
        RemoteCrypto.sha256Hex(canonicalData)
    }
}
