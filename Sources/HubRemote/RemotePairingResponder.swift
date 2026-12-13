internal import ABRemote
internal import CryptoKit
internal import Foundation

/// The Mac's half of pairing, without I/O: the challenge for a hello, and the check of the phone's proof.
struct RemotePairingResponder: Sendable {
    /// What the Mac keeps between its challenge and the phone's answer.
    struct Pending: Sendable {
        var offer: RemotePairingOffer
        var hello: RemotePairHello
        var device: PairedMobileDevice
        var macNonce: Data
        var challenge: RemotePairChallenge
        /// The six digits both screens show.
        var sas: String
    }

    let identity: RemoteHostIdentity

    /// Checks the offer and the hello and answers with the Mac's proof of the pairing secret.
    func challenge(for hello: RemotePairHello, offer: RemotePairingOffer, now: Date) throws -> Pending {
        guard hello.offerID == offer.offerID else {
            throw RemoteWireFailure(code: "offer_not_found", message: "no pairing offer has this id")
        }
        guard !offer.isExpired(at: now) else {
            throw RemoteWireFailure(code: "offer_expired", message: "the pairing offer expired")
        }
        guard offer.macSigningKey == identity.signingPublicKey,
              offer.macKeyAgreementKey == identity.keyAgreementPublicKey
        else { throw RemoteWireFailure(code: "offer_not_found", message: "the offer belongs to other keys") }
        let device: PairedMobileDevice
        do {
            device = try hello.pairedDevice(pairedAt: now)
        } catch {
            throw RemoteWireFailure(code: "bad_request", message: "the phone's keys or nonce are not valid")
        }
        let macNonce = RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength)
        let transcript = RemoteCrypto.pairingTranscript(.challenge, offer: offer, hello: hello, macNonce: macNonce)
        let phoneKey = try P256.KeyAgreement.PublicKey(x963Representation: hello.keyAgreementKey)
        let shared = try identity.keyAgreementKey.sharedSecretFromKeyAgreement(with: phoneKey)
        let sasTranscript = RemoteCrypto.pairingTranscript(.sas, offer: offer, hello: hello, macNonce: macNonce)
        return Pending(
            offer: offer,
            hello: hello,
            device: device,
            macNonce: macNonce,
            challenge: RemotePairChallenge(
                nonce: macNonce, mac: RemoteCrypto.pairingMAC(secret: offer.pairingSecret, transcript: transcript)),
            sas: RemoteCrypto.sasCode(sharedSecret: shared, transcript: sasTranscript))
    }

    /// The phone to store, when its proof over the `.complete` transcript is valid.
    func complete(_ message: RemotePairComplete, pending: Pending) throws -> PairedMobileDevice {
        let transcript = RemoteCrypto.pairingTranscript(
            .complete, offer: pending.offer, hello: pending.hello, macNonce: pending.macNonce)
        guard RemoteCrypto.verifyPairingMAC(message.mac, secret: pending.offer.pairingSecret, transcript: transcript)
        else { throw RemoteWireFailure(code: "pairing_failed", message: "the phone's proof does not match the offer") }
        return pending.device
    }

    /// A fresh offer for this Mac's keys.
    func makeOffer(macName: String, hosts: [String], port: UInt16, expiresAt: Date) throws -> RemotePairingOffer {
        let offer = RemotePairingOffer(
            offerID: UUID(),
            macName: RemoteDeviceName.sanitized(macName),
            macSigningKey: identity.signingPublicKey,
            macKeyAgreementKey: identity.keyAgreementPublicKey,
            pairingSecret: RemoteCrypto.randomBytes(count: RemoteCrypto.pairingSecretLength),
            hosts: hosts,
            port: port,
            expiresAt: expiresAt)
        try offer.validate()
        return offer
    }
}
