public import CryptoKit
public import Foundation

/// AES-256-GCM for one connection, with one key per direction.
///
/// A sealed message is an 8-byte big-endian counter, the ciphertext and the 16-byte tag. The nonce is a 4-byte
/// direction tag followed by the counter. Each direction counts from zero and the receiver accepts only the next
/// counter, so a replayed, dropped or reordered message is refused. After any error the connection must close.
public struct RemoteSessionCipher: Sendable {
    private static let counterLength = 8
    private static let tagLength = 16

    public let role: RemoteRole
    private let clientToServerKey: SymmetricKey
    private let serverToClientKey: SymmetricKey
    /// The counter of the next message this end seals.
    public private(set) var sendCounter: UInt64 = 0
    /// The counter this end expects on the next message it opens.
    public private(set) var receiveCounter: UInt64 = 0

    public init(role: RemoteRole, clientToServerKey: SymmetricKey, serverToClientKey: SymmetricKey) {
        self.role = role
        self.clientToServerKey = clientToServerKey
        self.serverToClientKey = serverToClientKey
    }

    public mutating func seal(_ plaintext: Data) throws -> Data {
        guard sendCounter < UInt64.max else { throw RemoteCryptoError.counterExhausted }
        let header = sendCounter.bigEndianData
        let box = try AES.GCM.seal(
            plaintext,
            using: key(from: role),
            nonce: try Self.nonce(from: role, counter: sendCounter),
            authenticating: header
        )
        sendCounter += 1
        return header + box.ciphertext + box.tag
    }

    public mutating func open(_ message: Data) throws -> Data {
        guard message.count >= Self.counterLength + Self.tagLength else {
            throw RemoteCryptoError.malformedCiphertext
        }
        let header = Data(message.prefix(Self.counterLength))
        let counter = header.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard counter == receiveCounter else {
            throw RemoteCryptoError.counterMismatch(expected: receiveCounter, received: counter)
        }
        let body = message.dropFirst(Self.counterLength)
        let sender: RemoteRole = role == .client ? .server : .client
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(
                nonce: try Self.nonce(from: sender, counter: counter),
                ciphertext: body.dropLast(Self.tagLength),
                tag: body.suffix(Self.tagLength)
            )
            plaintext = try AES.GCM.open(box, using: key(from: sender), authenticating: header)
        } catch {
            throw RemoteCryptoError.authenticationFailed
        }
        receiveCounter += 1
        return plaintext
    }

    private func key(from sender: RemoteRole) -> SymmetricKey {
        sender == .client ? clientToServerKey : serverToClientKey
    }

    private static func nonce(from sender: RemoteRole, counter: UInt64) throws -> AES.GCM.Nonce {
        let direction: UInt32 = sender == .client ? 1 : 2
        return try AES.GCM.Nonce(data: direction.bigEndianData + counter.bigEndianData)
    }
}
