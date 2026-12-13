import ABRemote
import CryptoKit
import Foundation
import Testing

/// Long-term keys of one side, as a test would hold them.
struct TestIdentity {
    let signing = P256.Signing.PrivateKey()
    let keyAgreement = P256.KeyAgreement.PrivateKey()

    var signingKey: Data { signing.publicKey.x963Representation }
    var keyAgreementKey: Data { keyAgreement.publicKey.x963Representation }

    func sign(_ data: Data) throws -> P256.Signing.ECDSASignature {
        try signing.signature(for: data)
    }
}

func makeOffer(mac: TestIdentity, macName: String = "Studio Mac") -> RemotePairingOffer {
    RemotePairingOffer(
        offerID: UUID(),
        macName: macName,
        macSigningKey: mac.signingKey,
        macKeyAgreementKey: mac.keyAgreementKey,
        pairingSecret: RemoteCrypto.randomBytes(count: RemoteCrypto.pairingSecretLength),
        hosts: ["192.168.0.12", "fe80::1c2d:3e4f", "studio.local"],
        port: 47_811,
        expiresAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
}

/// The link of `offer` with one query parameter replaced, or removed when `value` is `nil`.
private func link(_ offer: RemotePairingOffer, setting name: String, to value: String?) throws -> URL {
    var components = try #require(URLComponents(url: offer.deepLinkURL(), resolvingAgainstBaseURL: false))
    var items = (components.queryItems ?? []).filter { $0.name != name }
    if let value { items.append(URLQueryItem(name: name, value: value)) }
    components.queryItems = items
    return try #require(components.url)
}

@Suite("Pairing offer deep link")
struct PairingOfferTests {
    let offer = makeOffer(mac: TestIdentity())

    @Test func roundTripsThroughTheDeepLink() throws {
        let url = offer.deepLinkURL()
        #expect(url.scheme == "browserhub")
        #expect(url.host() == "pair")
        #expect(try RemotePairingOffer(deepLinkURL: url) == offer)
    }

    @Test func roundTripsANameWithReservedCharacters() throws {
        let named = makeOffer(mac: TestIdentity(), macName: "R&D = Mac + 맥 #1?")
        #expect(try RemotePairingOffer(deepLinkURL: named.deepLinkURL()).macName == "R&D = Mac + 맥 #1?")
    }

    @Test func usesBase64URLWithoutPadding() throws {
        let query = try #require(offer.deepLinkURL().query(percentEncoded: true))
        #expect(!query.contains("+") && !query.contains("/") && !query.contains("%3D"))
    }

    @Test func rejectsAnotherSchemeOrHost() throws {
        let text = offer.deepLinkURL().absoluteString
        let https = try #require(URL(string: text.replacingOccurrences(of: "browserhub://", with: "https://")))
        let unpair = try #require(URL(string: text.replacingOccurrences(of: "://pair?", with: "://unpair?")))
        #expect(throws: RemotePairingOfferError.invalidScheme) { try RemotePairingOffer(deepLinkURL: https) }
        #expect(throws: RemotePairingOfferError.invalidHost) { try RemotePairingOffer(deepLinkURL: unpair) }
    }

    @Test func rejectsAnotherVersion() throws {
        let url = try link(offer, setting: "v", to: "2")
        #expect(throws: RemotePairingOfferError.unsupportedVersion) { try RemotePairingOffer(deepLinkURL: url) }
    }

    @Test(arguments: RemotePairingOffer.Parameter.allCases)
    func rejectsAMissingParameter(_ parameter: RemotePairingOffer.Parameter) throws {
        let url = try link(offer, setting: parameter.rawValue, to: nil)
        #expect(throws: RemotePairingOfferError.missingParameter(parameter)) {
            try RemotePairingOffer(deepLinkURL: url)
        }
    }

    @Test func rejectsARepeatedParameter() throws {
        let url = try #require(URL(string: offer.deepLinkURL().absoluteString + "&p=1"))
        #expect(throws: RemotePairingOfferError.invalidParameter(.port)) { try RemotePairingOffer(deepLinkURL: url) }
    }

    @Test(arguments: ["soon", "-5", "0", "1700000000.5"])
    func rejectsAnInvalidExpiry(_ value: String) throws {
        let url = try link(offer, setting: "e", to: value)
        #expect(throws: RemotePairingOfferError.invalidParameter(.expiresAt)) {
            try RemotePairingOffer(deepLinkURL: url)
        }
    }

    @Test func reportsExpiry() {
        #expect(!offer.isExpired(at: offer.expiresAt.addingTimeInterval(-1)))
        #expect(offer.isExpired(at: offer.expiresAt))
        #expect(offer.isExpired())
    }

    @Test func rejectsKeysOfTheWrongSizeOrOffTheCurve() throws {
        let short = offer.macSigningKey.dropLast()
        var offCurve = offer.macKeyAgreementKey
        offCurve[offCurve.count - 1] ^= 0x01
        let compressed = P256.Signing.PrivateKey().publicKey.compressedRepresentation
        for key in [Data(short), compressed, Data(count: 65)] {
            let url = try link(offer, setting: "k", to: urlSafe(key))
            #expect(throws: RemotePairingOfferError.invalidParameter(.macSigningKey)) {
                try RemotePairingOffer(deepLinkURL: url)
            }
        }
        let url = try link(offer, setting: "g", to: urlSafe(offCurve))
        #expect(throws: RemotePairingOfferError.invalidParameter(.macKeyAgreementKey)) {
            try RemotePairingOffer(deepLinkURL: url)
        }
    }

    @Test func rejectsASecretOfTheWrongLength() throws {
        let url = try link(offer, setting: "s", to: urlSafe(Data(repeating: 7, count: 31)))
        #expect(throws: RemotePairingOfferError.invalidParameter(.pairingSecret)) {
            try RemotePairingOffer(deepLinkURL: url)
        }
    }

    @Test(arguments: [",", "mac.local,", "mac local", "mac.local,,10.0.0.2"])
    func rejectsInvalidHosts(_ hosts: String) throws {
        let url = try link(offer, setting: "h", to: hosts)
        #expect(throws: RemotePairingOfferError.invalidParameter(.hosts)) { try RemotePairingOffer(deepLinkURL: url) }
    }

    @Test(arguments: ["0", "65536", "-1", "http"])
    func rejectsAnInvalidPort(_ port: String) throws {
        let url = try link(offer, setting: "p", to: port)
        #expect(throws: RemotePairingOfferError.invalidParameter(.port)) { try RemotePairingOffer(deepLinkURL: url) }
    }

    @Test func sanitizesTheMacName() throws {
        let url = try link(offer, setting: "n", to: "Mac\u{202E}\n" + String(repeating: "x", count: 80))
        #expect(try RemotePairingOffer(deepLinkURL: url).macName == "Mac" + String(repeating: "x", count: 61))
    }

    private func urlSafe(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

@Suite("Pairing proof and confirmation code")
struct PairingProofTests {
    let mac = TestIdentity()
    let phone = TestIdentity()

    private func makeHello(for offer: RemotePairingOffer) -> RemotePairHello {
        RemotePairHello(
            offerID: offer.offerID,
            deviceID: UUID(),
            deviceName: "Test iPhone",
            signingKey: phone.signingKey,
            keyAgreementKey: phone.keyAgreementKey,
            nonce: RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength)
        )
    }

    @Test func macAndPhoneAgreeOnTheProofsAndTheCode() throws {
        // The phone reads the offer from the QR code; the Mac reads the hello and the phone the challenge from JSON.
        let offer = makeOffer(mac: mac)
        let scanned = try RemotePairingOffer(deepLinkURL: offer.deepLinkURL())
        let sentHello = makeHello(for: scanned)
        let hello = try RemoteWireCoder.decode(RemotePairHello.self, from: RemoteWireCoder.encode(sentHello))
        let device = try hello.pairedDevice(pairedAt: Date())
        let macNonce = RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength)

        let challenge = RemotePairChallenge(
            nonce: macNonce,
            mac: RemoteCrypto.pairingMAC(
                secret: offer.pairingSecret,
                transcript: RemoteCrypto.pairingTranscript(.challenge, offer: offer, hello: hello, macNonce: macNonce))
        )
        let phoneChallengeTranscript = RemoteCrypto.pairingTranscript(
            .challenge, offer: scanned, hello: sentHello, macNonce: challenge.nonce)
        #expect(RemoteCrypto.verifyPairingMAC(
            challenge.mac, secret: scanned.pairingSecret, transcript: phoneChallengeTranscript))

        let complete = RemotePairComplete(
            mac: RemoteCrypto.pairingMAC(
                secret: scanned.pairingSecret,
                transcript: RemoteCrypto.pairingTranscript(
                    .complete, offer: scanned, hello: sentHello, macNonce: challenge.nonce))
        )
        let macCompleteTranscript = RemoteCrypto.pairingTranscript(
            .complete, offer: offer, hello: hello, macNonce: macNonce)
        #expect(RemoteCrypto.verifyPairingMAC(
            complete.mac, secret: offer.pairingSecret, transcript: macCompleteTranscript))
        // The Mac's proof is not accepted as the phone's.
        #expect(!RemoteCrypto.verifyPairingMAC(
            challenge.mac, secret: offer.pairingSecret, transcript: macCompleteTranscript))

        let phoneCode = RemoteCrypto.sasCode(
            sharedSecret: try phone.keyAgreement.sharedSecretFromKeyAgreement(
                with: P256.KeyAgreement.PublicKey(x963Representation: scanned.macKeyAgreementKey)),
            transcript: RemoteCrypto.pairingTranscript(
                .sas, offer: scanned, hello: sentHello, macNonce: challenge.nonce)
        )
        let macCode = RemoteCrypto.sasCode(
            sharedSecret: try mac.keyAgreement.sharedSecretFromKeyAgreement(
                with: P256.KeyAgreement.PublicKey(x963Representation: device.keyAgreementKey)),
            transcript: RemoteCrypto.pairingTranscript(.sas, offer: offer, hello: hello, macNonce: macNonce)
        )
        #expect(phoneCode == macCode)
        #expect(phoneCode.count == 6 && phoneCode.allSatisfy { $0.isASCII && $0.isNumber })
    }

    @Test func rejectsAProofMadeWithAnotherSecret() {
        let offer = makeOffer(mac: mac)
        let hello = makeHello(for: offer)
        let macNonce = RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength)
        let transcript = RemoteCrypto.pairingTranscript(.complete, offer: offer, hello: hello, macNonce: macNonce)
        let guessed = RemoteCrypto.pairingMAC(secret: Data(repeating: 0x41, count: 32), transcript: transcript)

        #expect(!RemoteCrypto.verifyPairingMAC(guessed, secret: offer.pairingSecret, transcript: transcript))
        #expect(!RemoteCrypto.verifyPairingMAC(Data(), secret: offer.pairingSecret, transcript: transcript))
    }

    @Test func rejectsAProofForAChangedHello() {
        let offer = makeOffer(mac: mac)
        let hello = makeHello(for: offer)
        let macNonce = RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength)
        let proof = RemoteCrypto.pairingMAC(
            secret: offer.pairingSecret,
            transcript: RemoteCrypto.pairingTranscript(.complete, offer: offer, hello: hello, macNonce: macNonce))

        var swapped = hello
        swapped.signingKey = TestIdentity().signingKey
        let transcript = RemoteCrypto.pairingTranscript(.complete, offer: offer, hello: swapped, macNonce: macNonce)
        #expect(!RemoteCrypto.verifyPairingMAC(proof, secret: offer.pairingSecret, transcript: transcript))
    }

    @Test func aDifferentKeyOrTranscriptGivesADifferentCode() throws {
        let transcript = Data("transcript".utf8)
        let shared = try phone.keyAgreement.sharedSecretFromKeyAgreement(with: mac.keyAgreement.publicKey)
        let other = try TestIdentity().keyAgreement.sharedSecretFromKeyAgreement(with: mac.keyAgreement.publicKey)
        let code = RemoteCrypto.sasCode(sharedSecret: shared, transcript: transcript)

        #expect(code == RemoteCrypto.sasCode(sharedSecret: shared, transcript: transcript))
        // Two independent six-digit codes are equal once in a million runs; three at once never in practice.
        let others = [
            RemoteCrypto.sasCode(sharedSecret: other, transcript: transcript),
            RemoteCrypto.sasCode(sharedSecret: shared, transcript: Data("transcript2".utf8)),
            RemoteCrypto.sasCode(sharedSecret: other, transcript: Data("transcript3".utf8))
        ]
        #expect(others != [code, code, code])
    }

    @Test func helloValidationRejectsBadKeysAndNonces() throws {
        let offer = makeOffer(mac: mac)
        var badKey = makeHello(for: offer)
        badKey.keyAgreementKey = Data(count: 65)
        var badNonce = makeHello(for: offer)
        badNonce.nonce = Data(count: 8)
        var named = makeHello(for: offer)
        named.deviceName = "  My\u{0007} Phone\n"

        #expect(throws: RemoteCryptoError.invalidPublicKey) { try badKey.pairedDevice(pairedAt: Date()) }
        #expect(throws: RemoteCryptoError.invalidNonce) { try badNonce.pairedDevice(pairedAt: Date()) }
        let device = try named.pairedDevice(pairedAt: Date(timeIntervalSince1970: 10))
        #expect(device.name == "My Phone")
        #expect(device.id == named.deviceID && !device.revoked && device.lastSeenAt == nil)
    }
}
