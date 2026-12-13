import Foundation

struct PairedMacHost: Codable {
    let macName: String
    let hosts: [String]
    let port: UInt16
    let pinnedMacSigningKey: Data
    let macKeyAgreementKey: Data
    var pairedAt: Date
}

enum PairedHostStore {
    static func load() throws -> PairedMacHost? { try Keychain.load("mac") }
    static func save(_ host: PairedMacHost) throws { try Keychain.save(host, as: "mac") }

    static func reset() throws {
        try Keychain.remove("mac")
        try Keychain.remove("identity")
    }
}
