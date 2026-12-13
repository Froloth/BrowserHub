import ABRemote
import CryptoKit
import Foundation
@testable import HubRemote
import Testing

/// Pairing frames `0x01` to `0x04` and `0x7F` over a real loopback TCP connection.
@Suite struct RemotePairingTests {
    @Test func pairingStoresThePhoneOnceAndRefusesAReplay() async throws {
        let confirmed = LogLines()
        let bridge = try await TestBridge.start { sas, _ in
            confirmed.append(sas)
            return true
        }
        let offer = try bridge.makeOffer()
        // The phone reads the offer from the QR code's deep link.
        let scanned = try RemotePairingOffer(deepLinkURL: offer.deepLinkURL())
        let phone = TestPhone()
        let result = try await phone.pair(scanned, port: bridge.port)

        #expect(result.done.first == RemoteWireTag.pairDone.rawValue)
        let done = try RemoteWireCoder.decode(RemotePairDone.self, from: Data(result.done.dropFirst()))
        #expect(done == RemotePairDone(ok: true, macName: "Test Mac"))
        #expect(result.sas.count == 6)
        #expect(confirmed.all == [result.sas], "the Mac computed the same code as the phone")
        #expect(bridge.logLines.all.contains { $0.contains(result.sas) })
        let stored = try #require(try bridge.store.loadRegistry().device(id: phone.deviceID))
        #expect(stored.signingKey == phone.signingKey.publicKey.x963Representation)
        #expect(stored.revoked == false)
        #expect(try bridge.store.loadOffer() == nil, "the one-time offer is deleted")
        let mode = try FileManager.default.attributesOfItem(atPath: bridge.store.devicesPath)[.posixPermissions]
        #expect(mode as? Int == 0o600)

        let intruder = TestPhone(name: "Replay")
        let replay = try await intruder.firstAnswer(
            port: bridge.port, tag: .pairHello, intruder.hello(for: scanned))
        #expect(try TestPhone.failure(in: replay).code == "offer_not_found")
        #expect(try bridge.store.loadRegistry().device(id: intruder.deviceID) == nil)
        await bridge.stop()
    }

    @Test func anExpiredOfferIsRefusedAndDeleted() async throws {
        let bridge = try await TestBridge.start()
        let offer = try bridge.makeOffer(expiresIn: -1)
        let phone = TestPhone()
        let answer = try await phone.firstAnswer(port: bridge.port, tag: .pairHello, phone.hello(for: offer))
        #expect(try TestPhone.failure(in: answer).code == "offer_expired")
        #expect(try bridge.store.loadOffer() == nil)
        #expect(try bridge.store.loadRegistry().devices.isEmpty)
        await bridge.stop()
    }

    @Test func aWrongSecretFailsWithoutBurningTheOffer() async throws {
        let bridge = try await TestBridge.start()
        let offer = try bridge.makeOffer()
        let forged = try await TestPhone().pair(
            offer, port: bridge.port, secret: RemoteCrypto.randomBytes(count: RemoteCrypto.pairingSecretLength))
        #expect(try TestPhone.failure(in: forged.done).code == "pairing_failed")
        #expect(try bridge.store.loadRegistry().devices.isEmpty)

        let phone = TestPhone()
        let retry = try await phone.pair(offer, port: bridge.port)
        #expect(retry.done.first == RemoteWireTag.pairDone.rawValue)
        #expect(try bridge.store.loadRegistry().device(id: phone.deviceID) != nil)
        await bridge.stop()
    }

    @Test func theOwnerCanRejectTheCode() async throws {
        let bridge = try await TestBridge.start { _, _ in false }
        let offer = try bridge.makeOffer()
        let rejected = try await TestPhone().pair(offer, port: bridge.port)
        #expect(try TestPhone.failure(in: rejected.done).code == "pairing_rejected")
        #expect(try bridge.store.loadRegistry().devices.isEmpty)
        await bridge.stop()
    }

    @Test func anUnknownOfferOrFrameIsRefused() async throws {
        let bridge = try await TestBridge.start()
        _ = try bridge.makeOffer()
        let phone = TestPhone()
        var stray = phone.hello(for: try bridge.makeOffer())
        stray.offerID = UUID()
        let unknown = try await phone.firstAnswer(port: bridge.port, tag: .pairHello, stray)
        #expect(try TestPhone.failure(in: unknown).code == "offer_not_found")
        let unexpected = try await phone.firstAnswer(
            port: bridge.port, tag: .pairComplete, RemotePairComplete(mac: Data()))
        #expect(try TestPhone.failure(in: unexpected).code == "unexpected_frame")
        await bridge.stop()
    }

    @Test func theResponderBindsTheOfferToThisMacsKeys() throws {
        let responder = RemotePairingResponder(identity: .generate())
        let offer = try responder.makeOffer(
            macName: "Mac\u{202E}Evil", hosts: ["100.64.0.1"], port: 49_588, expiresAt: Date().addingTimeInterval(60))
        #expect(offer.macName == "MacEvil", "control and format characters are dropped")
        #expect(offer.pairingSecret.count == 32)
        let other = RemotePairingResponder(identity: .generate())
        #expect(throws: RemoteWireFailure.self) {
            try other.challenge(for: TestPhone().hello(for: offer), offer: offer, now: Date())
        }
    }
}
