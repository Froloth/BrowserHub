internal import ABCore
internal import ABRemote
internal import ABSystem
internal import CryptoKit
internal import Darwin
internal import Foundation

/// The Mac's long-term P-256 keys. The phone pins the signing key from the pairing offer; the key agreement key
/// gives the pairing confirmation code. The private keys stay in `remote-host.json`.
struct RemoteHostIdentity: Sendable {
    let signingKey: P256.Signing.PrivateKey
    let keyAgreementKey: P256.KeyAgreement.PrivateKey

    var signingPublicKey: Data { signingKey.publicKey.x963Representation }
    var keyAgreementPublicKey: Data { keyAgreementKey.publicKey.x963Representation }

    static func generate() -> Self {
        Self(signingKey: P256.Signing.PrivateKey(), keyAgreementKey: P256.KeyAgreement.PrivateKey())
    }
}

/// The remote files in `BROWSERHUB_HOME`, each owner-only (`0600`) and written atomically:
///
/// - `remote-host.json`: the Mac's private keys.
/// - `remote-devices.json`: the ``RemoteDeviceRegistry`` of paired phones (public keys only).
/// - `remote-offer.json`: the one live pairing offer, deleted when a phone pairs or the offer expires.
/// - `remote-swiftail.json`: the ``RemoteSwiftailEndpoint`` where the Swiftail node was last reachable.
/// - `swiftail/`: the Swiftail node's own state (its tailnet identity), `0700`. Nothing here deletes it.
struct RemoteHostStore: Sendable {
    static let hostFileName = "remote-host.json"
    static let devicesFileName = "remote-devices.json"
    static let offerFileName = "remote-offer.json"
    static let swiftailEndpointFileName = "remote-swiftail.json"
    static let swiftailStateDirectoryName = "swiftail"

    let directory: String

    var hostPath: String { directory + "/" + Self.hostFileName }
    var devicesPath: String { directory + "/" + Self.devicesFileName }
    var offerPath: String { directory + "/" + Self.offerFileName }
    var swiftailEndpointPath: String { directory + "/" + Self.swiftailEndpointFileName }
    var swiftailStatePath: String { directory + "/" + Self.swiftailStateDirectoryName }

    /// The store in the BrowserHub home of `environment`.
    static func resolve(environment: [String: String], userHome: String) throws(ABError) -> Self {
        Self(directory: try AppPaths.resolve(environment: environment, userHome: userHome).home)
    }

    func loadOrCreateIdentity() throws -> RemoteHostIdentity {
        if let stored = try load(StoredHostKeys.self, from: hostPath) {
            guard stored.version == StoredHostKeys.currentVersion else { throw RemoteFileError.malformed(hostPath) }
            return RemoteHostIdentity(
                signingKey: try P256.Signing.PrivateKey(rawRepresentation: stored.signingKey),
                keyAgreementKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: stored.keyAgreementKey))
        }
        let identity = RemoteHostIdentity.generate()
        try save(
            StoredHostKeys(
                version: StoredHostKeys.currentVersion,
                signingKey: identity.signingKey.rawRepresentation,
                keyAgreementKey: identity.keyAgreementKey.rawRepresentation),
            to: hostPath)
        return identity
    }

    func loadRegistry() throws -> RemoteDeviceRegistry {
        try load(RemoteDeviceRegistry.self, from: devicesPath) ?? RemoteDeviceRegistry()
    }

    func saveRegistry(_ registry: RemoteDeviceRegistry) throws {
        try save(registry, to: devicesPath)
    }

    /// Reads, changes and writes the registry under an exclusive lock, so a `revoke` in another process is never
    /// overwritten by a stale copy. Returns what `body` returns.
    @discardableResult
    func updateRegistry<Result>(_ body: (inout RemoteDeviceRegistry) -> Result) throws -> Result {
        try PrivateDirectory.ensure(directory)
        let lock = open(devicesPath + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw RemoteFileError.system(function: "open", path: devicesPath, code: errno) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else {
            throw RemoteFileError.system(function: "flock", path: devicesPath, code: errno)
        }
        var registry = try loadRegistry()
        let result = body(&registry)
        try saveRegistry(registry)
        return result
    }

    func loadOffer() throws -> RemotePairingOffer? {
        try load(RemotePairingOffer.self, from: offerPath)
    }

    func saveOffer(_ offer: RemotePairingOffer) throws {
        try save(offer, to: offerPath)
    }

    func deleteOffer() {
        RemotePrivateFile.remove(offerPath)
    }

    func loadSwiftailEndpoint() throws -> RemoteSwiftailEndpoint? {
        try load(RemoteSwiftailEndpoint.self, from: swiftailEndpointPath)
    }

    func saveSwiftailEndpoint(_ endpoint: RemoteSwiftailEndpoint) throws {
        try save(endpoint, to: swiftailEndpointPath)
    }

    private func load<Value: Decodable>(_ type: Value.Type, from path: String) throws -> Value? {
        guard let data = try RemotePrivateFile.read(path) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw RemoteFileError.malformed(path)
        }
    }

    private func save(_ value: some Encodable, to path: String) throws {
        try PrivateDirectory.ensure(directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try RemotePrivateFile.write(try encoder.encode(value), to: path)
    }
}

/// The JSON form of `remote-host.json`: raw P-256 private keys as base64.
private struct StoredHostKeys: Codable {
    static let currentVersion = 1

    var version: Int
    var signingKey: Data
    var keyAgreementKey: Data
}
