import ABRemote
import CryptoKit
import Foundation
import Testing

@Suite("SIGMA handshake")
struct HandshakeTests {
    let mac = TestIdentity()
    let phone = TestIdentity()
    let deviceID = UUID()

    private func registry(revoked: Bool = false) -> RemoteDeviceRegistry {
        var registry = RemoteDeviceRegistry()
        registry.upsert(PairedMobileDevice(
            id: deviceID,
            name: "Test iPhone",
            signingKey: phone.signingKey,
            keyAgreementKey: phone.keyAgreementKey,
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000),
            revoked: revoked
        ))
        return registry
    }

    private func makeClient(pinning macKey: Data? = nil) throws -> RemoteHandshakeClient {
        try RemoteHandshakeClient(
            deviceID: deviceID, deviceSigningKey: phone.signingKey, pinnedMacSigningKey: macKey ?? mac.signingKey)
    }

    /// Passes a message through its JSON form, as the transport does.
    private func overTheWire<Message: Codable>(_ message: Message) throws -> Message {
        try RemoteWireCoder.decode(Message.self, from: RemoteWireCoder.encode(message))
    }

    @Test func bothSidesDeriveTheSameSession() throws {
        var client = try makeClient()
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)

        let serverHello = try server.receive(overTheWire(client.hello), registry: registry(), sign: mac.sign)
        let clientResult = try client.receive(overTheWire(serverHello), sign: phone.sign)
        let serverResult = try server.receive(overTheWire(clientResult.finish))
        var clientCipher = clientResult.cipher
        var serverCipher = serverResult.cipher

        #expect(serverResult.device.id == deviceID)
        #expect(clientCipher.role == .client && serverCipher.role == .server)
        let request = Data("takeControl".utf8)
        let reply = Data("controlState".utf8)
        #expect(try serverCipher.open(clientCipher.seal(request)) == request)
        #expect(try clientCipher.open(serverCipher.seal(reply)) == reply)
    }

    @Test func everyHandshakeUsesFreshKeys() throws {
        func session() throws -> (client: RemoteSessionCipher, server: RemoteSessionCipher) {
            var client = try makeClient()
            var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
            let serverHello = try server.receive(client.hello, registry: registry(), sign: mac.sign)
            let clientResult = try client.receive(serverHello, sign: phone.sign)
            return (clientResult.cipher, try server.receive(clientResult.finish).cipher)
        }
        var first = try session()
        var second = try session()
        let sealed = try first.client.seal(Data("frame".utf8))

        #expect(throws: RemoteCryptoError.authenticationFailed) { try second.server.open(sealed) }
        #expect(try first.server.open(sealed) == Data("frame".utf8))
    }

    @Test func clientRejectsAMacThatIsNotThePinnedOne() throws {
        let impostor = TestIdentity()
        var client = try makeClient()
        var server = try RemoteHandshakeServer(macSigningKey: impostor.signingKey)
        let serverHello = try server.receive(client.hello, registry: registry(), sign: impostor.sign)

        #expect(throws: RemoteCryptoError.invalidSignature) { try client.receive(serverHello, sign: phone.sign) }
    }

    @Test func clientRejectsWhenItPinnedAnotherKey() throws {
        var client = try makeClient(pinning: TestIdentity().signingKey)
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        let serverHello = try server.receive(client.hello, registry: registry(), sign: mac.sign)

        #expect(throws: RemoteCryptoError.invalidSignature) { try client.receive(serverHello, sign: phone.sign) }
    }

    @Test func serverRejectsAnUnknownDevice() throws {
        let client = try makeClient()
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)

        #expect(throws: RemoteCryptoError.unknownDevice(deviceID)) {
            try server.receive(client.hello, registry: RemoteDeviceRegistry(), sign: mac.sign)
        }
    }

    @Test func serverRejectsARevokedDeviceBeforeSigning() throws {
        let client = try makeClient()
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        var signed = false

        #expect(throws: RemoteCryptoError.revokedDevice(deviceID)) {
            try server.receive(client.hello, registry: registry(revoked: true)) { data in
                signed = true
                return try mac.sign(data)
            }
        }
        #expect(!signed)
    }

    @Test func serverRejectsAPhoneThatSignsWithAnotherKey() throws {
        let thief = TestIdentity()
        var client = try RemoteHandshakeClient(
            deviceID: deviceID, deviceSigningKey: phone.signingKey, pinnedMacSigningKey: mac.signingKey)
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        let serverHello = try server.receive(client.hello, registry: registry(), sign: mac.sign)
        let finish = try client.receive(serverHello, sign: thief.sign).finish

        #expect(throws: RemoteCryptoError.invalidSignature) { try server.receive(finish) }
    }

    @Test func serverRejectsAPhoneThatClaimsAnotherKey() throws {
        // A stolen device ID with the thief's own key pair: the transcripts differ, so the Mac's proof fails first.
        let thief = TestIdentity()
        var client = try RemoteHandshakeClient(
            deviceID: deviceID, deviceSigningKey: thief.signingKey, pinnedMacSigningKey: mac.signingKey)
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        let serverHello = try server.receive(client.hello, registry: registry(), sign: mac.sign)

        #expect(throws: RemoteCryptoError.invalidSignature) { try client.receive(serverHello, sign: thief.sign) }
    }

    @Test func rejectsTamperedHandshakeMessages() throws {
        var client = try makeClient()
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        var serverHello = try server.receive(client.hello, registry: registry(), sign: mac.sign)
        serverHello.mac[0] ^= 0x01
        #expect(throws: RemoteCryptoError.invalidMAC) { try client.receive(serverHello, sign: phone.sign) }

        var secondClient = try makeClient()
        var secondServer = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        var hello = try secondServer.receive(secondClient.hello, registry: registry(), sign: mac.sign)
        hello.nonce[0] ^= 0x01
        #expect(throws: RemoteCryptoError.invalidSignature) { try secondClient.receive(hello, sign: phone.sign) }

        var thirdClient = try makeClient()
        var thirdServer = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        let intact = try thirdServer.receive(thirdClient.hello, registry: registry(), sign: mac.sign)
        var finish = try thirdClient.receive(intact, sign: phone.sign).finish
        finish.mac[0] ^= 0x01
        #expect(throws: RemoteCryptoError.invalidMAC) { try thirdServer.receive(finish) }
    }

    @Test func rejectsMalformedHellos() throws {
        var badKey = try makeClient().hello
        badKey.ephemeralKey = Data(count: 65)
        var badNonce = try makeClient().hello
        badNonce.nonce = Data(count: 16)
        var badVersion = try makeClient().hello
        badVersion.version = 2

        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        #expect(throws: RemoteCryptoError.invalidPublicKey) {
            try server.receive(badKey, registry: registry(), sign: mac.sign)
        }
        server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        #expect(throws: RemoteCryptoError.invalidNonce) {
            try server.receive(badNonce, registry: registry(), sign: mac.sign)
        }
        server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        #expect(throws: RemoteCryptoError.unsupportedVersion(2)) {
            try server.receive(badVersion, registry: registry(), sign: mac.sign)
        }
        #expect(throws: RemoteCryptoError.invalidPublicKey) { try RemoteHandshakeServer(macSigningKey: Data()) }
        #expect(throws: RemoteCryptoError.invalidPublicKey) { try makeClient(pinning: Data(count: 65)) }
    }

    @Test func eachStepRunsOnce() throws {
        var early = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        #expect(throws: RemoteCryptoError.invalidState) {
            try early.receive(RemoteAuthClientFinish(signature: Data(), mac: Data()))
        }

        var client = try makeClient()
        var server = try RemoteHandshakeServer(macSigningKey: mac.signingKey)
        let serverHello = try server.receive(client.hello, registry: registry(), sign: mac.sign)
        #expect(throws: RemoteCryptoError.invalidState) {
            try server.receive(client.hello, registry: registry(), sign: mac.sign)
        }
        let finish = try client.receive(serverHello, sign: phone.sign).finish
        #expect(throws: RemoteCryptoError.invalidState) { try client.receive(serverHello, sign: phone.sign) }
        // The repeated hello ended the server's handshake, so the finish is refused too.
        #expect(throws: RemoteCryptoError.invalidState) { try server.receive(finish) }
    }
}

@Suite("Session cipher")
struct SessionCipherTests {
    private func makePair() -> (client: RemoteSessionCipher, server: RemoteSessionCipher) {
        let clientToServer = SymmetricKey(size: .bits256)
        let serverToClient = SymmetricKey(size: .bits256)
        return (
            RemoteSessionCipher(role: .client, clientToServerKey: clientToServer, serverToClientKey: serverToClient),
            RemoteSessionCipher(role: .server, clientToServerKey: clientToServer, serverToClientKey: serverToClient)
        )
    }

    @Test func encryptsBothDirectionsWithIndependentCounters() throws {
        var (client, server) = makePair()
        for index in 0..<3 {
            let message = Data("input \(index)".utf8)
            #expect(try server.open(client.seal(message)) == message)
        }
        let frame = RemoteCrypto.randomBytes(count: 4096)
        #expect(try client.open(server.seal(frame)) == frame)
        #expect(try client.open(server.seal(Data())).isEmpty)

        #expect(client.sendCounter == 3 && client.receiveCounter == 2)
        #expect(server.sendCounter == 2 && server.receiveCounter == 3)
    }

    @Test func sealedBytesCarryTheCounterAndHideThePlaintext() throws {
        var (client, _) = makePair()
        let plaintext = Data("secret text".utf8)
        _ = try client.seal(plaintext)
        let sealed = try client.seal(plaintext)

        #expect(sealed.count == 8 + plaintext.count + 16)
        #expect(Array(sealed.prefix(8)) == [0, 0, 0, 0, 0, 0, 0, 1])
        #expect(sealed.dropFirst(8).prefix(plaintext.count) != plaintext)
    }

    @Test(arguments: [8, 11, 26])
    func rejectsATamperedMessage(_ offset: Int) throws {
        // Offsets in the 27 bytes: the first ciphertext byte, the first tag byte and the last tag byte.
        var (client, server) = makePair()
        var sealed = try client.seal(Data("tap".utf8))
        try #require(sealed.count == 27)
        sealed[offset] ^= 0x80

        #expect(throws: RemoteCryptoError.authenticationFailed) { try server.open(sealed) }
        #expect(server.receiveCounter == 0)
    }

    @Test func rejectsAReplay() throws {
        var (client, server) = makePair()
        let sealed = try client.seal(Data("tap".utf8))
        _ = try server.open(sealed)

        #expect(throws: RemoteCryptoError.counterMismatch(expected: 1, received: 0)) { try server.open(sealed) }
    }

    @Test func rejectsOutOfOrderAndDroppedMessages() throws {
        var (client, server) = makePair()
        let first = try client.seal(Data("down".utf8))
        let second = try client.seal(Data("up".utf8))

        #expect(throws: RemoteCryptoError.counterMismatch(expected: 0, received: 1)) { try server.open(second) }
        #expect(try server.open(first) == Data("down".utf8))
        #expect(try server.open(second) == Data("up".utf8))
    }

    @Test func rejectsARewrittenCounter() throws {
        var (client, server) = makePair()
        _ = try server.open(client.seal(Data("down".utf8)))
        let second = try client.seal(Data("up".utf8))
        var third = try client.seal(Data("again".utf8))
        third[7] = 1

        // The header now names the expected counter, but the message was sealed under counter 2.
        #expect(throws: RemoteCryptoError.authenticationFailed) { try server.open(third) }
        #expect(try server.open(second) == Data("up".utf8))
    }

    @Test func rejectsAMessageReflectedToItsSender() throws {
        var (client, _) = makePair()
        let sealed = try client.seal(Data("tap".utf8))

        #expect(throws: RemoteCryptoError.authenticationFailed) { try client.open(sealed) }
    }

    @Test func rejectsAMessageShorterThanCounterAndTag() {
        var (_, server) = makePair()
        #expect(throws: RemoteCryptoError.malformedCiphertext) { try server.open(Data(count: 23)) }
        #expect(throws: RemoteCryptoError.malformedCiphertext) { try server.open(Data()) }
    }

    @Test func opensASliceOfALargerBuffer() throws {
        var (client, server) = makePair()
        let sealed = try client.seal(Data("slice".utf8))
        let buffer = Data([0xFF, 0xFF]) + sealed

        #expect(try server.open(buffer.dropFirst(2)) == Data("slice".utf8))
    }
}
