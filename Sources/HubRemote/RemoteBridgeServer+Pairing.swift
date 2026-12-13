internal import ABRemote
internal import Foundation
internal import Synchronization

extension RemoteBridgeServer {
    /// One pairing: hello, challenge with the confirmation code, the phone's proof, then the phone is stored and
    /// the offer deleted so it cannot be used again.
    func pair(_ frame: Data, stream: RemoteFrameStream) async throws {
        let hello = try RemoteFrameStream.decodeTagged(frame, .pairHello, as: RemotePairHello.self)
        let offer = try claimOffer(hello.offerID)
        var paired = false
        defer { if !paired { releaseOffer(hello.offerID) } }
        let responder = RemotePairingResponder(identity: configuration.identity)
        let pending = try responder.challenge(for: hello, offer: offer, now: Date())
        log("pairing \(pending.device.name): the phone must show \(pending.sas)")
        try await stream.sendTagged(.pairChallenge, pending.challenge)
        let complete = try await stream.receiveTagged(.pairComplete, as: RemotePairComplete.self)
        let device = try responder.complete(complete, pending: pending)
        if let confirm = configuration.confirmPairing, !(await confirm(pending.sas, device)) {
            throw RemoteWireFailure(code: "pairing_rejected", message: "the Mac's owner did not confirm the code")
        }
        consumeOffer(hello.offerID)
        paired = true
        try configuration.store.updateRegistry { $0.upsert(device) }
        try await stream.sendTagged(.pairDone, RemotePairDone(ok: true, macName: configuration.context.macName))
        log("paired \(device.name) (\(device.id.uuidString))")
        eventSink.yield(.paired(device))
    }

    /// The live offer with this id, reserved for one connection at a time. An expired offer is deleted.
    private func claimOffer(_ id: UUID) throws -> RemotePairingOffer {
        let store = configuration.store
        return try state.withLock { state throws -> RemotePairingOffer in
            guard let offer = try store.loadOffer(), offer.offerID == id else {
                throw RemoteWireFailure(code: "offer_not_found", message: "no live pairing offer has this id")
            }
            guard !offer.isExpired(at: Date()) else {
                store.deleteOffer()
                throw RemoteWireFailure(code: "offer_expired", message: "the pairing offer expired")
            }
            guard state.claimedOffers.insert(id).inserted else {
                throw RemoteWireFailure(code: "offer_busy", message: "another phone is pairing with this offer")
            }
            return offer
        }
    }

    private func releaseOffer(_ id: UUID) {
        _ = state.withLock { $0.claimedOffers.remove(id) }
    }

    /// Deletes the offer file when it still holds this offer.
    private func consumeOffer(_ id: UUID) {
        let store = configuration.store
        state.withLock { state in
            if (try? store.loadOffer())?.offerID == id { store.deleteOffer() }
            state.claimedOffers.remove(id)
        }
    }
}
