import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum Keychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "키체인에 접근할 수 없습니다 (\(status))." }
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.oozoofrog.BrowserHubMobile",
         kSecAttrAccount as String: account]
    }

    static func load<T: Decodable>(_ account: String) throws -> T? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func save(_ value: some Encodable, as account: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(value),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let request = query(account)
        var status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(request.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

struct DeviceIdentityStore: Codable {
    let id: UUID
    private let enclave: Bool
    private let signing: Data
    private let agreement: Data

    static func current() throws -> Self {
        if let saved: Self = try Keychain.load("identity") { return saved }
        let identity: Self
        if SecureEnclave.isAvailable,
           let signer = try? SecureEnclave.P256.Signing.PrivateKey(),
           let exchange = try? SecureEnclave.P256.KeyAgreement.PrivateKey() {
            identity = Self(id: UUID(), enclave: true, signing: signer.dataRepresentation,
                            agreement: exchange.dataRepresentation)
        } else {
            identity = Self(id: UUID(), enclave: false, signing: P256.Signing.PrivateKey().rawRepresentation,
                            agreement: P256.KeyAgreement.PrivateKey().rawRepresentation)
        }
        try Keychain.save(identity, as: "identity")
        return identity
    }

    var signingKey: Data {
        get throws {
            if enclave {
                return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: signing).publicKey.x963Representation
            }
            return try P256.Signing.PrivateKey(rawRepresentation: signing).publicKey.x963Representation
        }
    }

    func sign(_ input: Data) throws -> P256.Signing.ECDSASignature {
        if enclave {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: signing).signature(for: input)
        }
        return try P256.Signing.PrivateKey(rawRepresentation: signing).signature(for: input)
    }

    func exchange(with peer: Data) throws -> (publicKey: Data, secret: SharedSecret) {
        let remote = try P256.KeyAgreement.PublicKey(x963Representation: peer)
        if enclave {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: agreement)
            return (key.publicKey.x963Representation, try key.sharedSecretFromKeyAgreement(with: remote))
        }
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: agreement)
        return (key.publicKey.x963Representation, try key.sharedSecretFromKeyAgreement(with: remote))
    }
}

func authenticateUser(reason: String) async throws {
    let context = LAContext()
    guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
        throw CancellationError()
    }
    try Task.checkCancellation()
}
