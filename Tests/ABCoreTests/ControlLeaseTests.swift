import ABCore
import Testing

@Suite struct ControlLeaseTests {
    private static let gate = GateInfo(kind: .captcha, marker: "data-ab-gate", tab: .first)

    private static func owner(_ token: String) throws -> ControlOwner {
        try ControlOwner(token)
    }

    @Test func aLeaseWalksFromAgentToHandoffToHumanAndBack() throws {
        var lease = ControlLease()
        #expect(lease.state == .agentControl)
        #expect(!lease.isHumanControlled)

        let step1 = lease.request(.agentRequested("2FA code"))
        #expect(step1)
        #expect(lease.state == .handoffRequested(.agentRequested("2FA code")))
        #expect(!lease.isHumanControlled)

        let person = try Self.owner("tui-1")
        let step2 = try lease.accept(owner: person, preTakeoverURL: "https://example.test/login")
        #expect(step2)
        #expect(lease.state == .humanControl(owner: person, preTakeoverURL: "https://example.test/login"))
        #expect(lease.isHumanControlled)
        #expect(lease.isHeld(by: person))
        #expect(!lease.isHeld(by: .cli))

        let release = try lease.release(owner: person)
        #expect(release == ControlRelease(preTakeoverURL: "https://example.test/login", forced: false))
        #expect(lease.state == .agentControl)
    }

    @Test func takeOverOffersControlOnBehalfOfThePersonWhenNobodyAsked() throws {
        var lease = ControlLease()
        let step3 = try lease.takeOver(owner: .cli, preTakeoverURL: "about:blank")
        #expect(step3)
        #expect(lease.state == .humanControl(owner: .cli, preTakeoverURL: "about:blank"))
        // The same owner again changes nothing and keeps the URL of the first takeover.
        let step4 = try lease.takeOver(owner: .cli, preTakeoverURL: "https://later.test/")
        #expect(step4 == false)
        #expect(lease.state == .humanControl(owner: .cli, preTakeoverURL: "about:blank"))

        var requested = ControlLease()
        requested.request(.gateDetected(Self.gate))
        let step5 = try requested.takeOver(owner: .cli, preTakeoverURL: "https://gate.test/")
        #expect(step5)
        #expect(requested.isHeld(by: .cli))
    }

    @Test func acceptingWithoutAnOfferIsRejected() {
        var lease = ControlLease()
        let error = #expect(throws: ABError.self) { try lease.accept(owner: .cli, preTakeoverURL: "") }
        #expect(error?.code == .internalError)
        #expect(lease.state == .agentControl)
    }

    @Test func onlyTheOwnerOrForceReleasesALease() throws {
        let person = try Self.owner("alice")
        let other = try Self.owner("bob")
        var lease = ControlLease()
        try lease.takeOver(owner: person, preTakeoverURL: "https://a.test/")

        for wrong in [other, nil] as [ControlOwner?] {
            let refused = #expect(throws: ABError.self) { try lease.release(owner: wrong) }
            #expect(refused?.code == .humanRequired)
            #expect(refused?.code.exitCode == .humanRequired)
            #expect(lease.isHeld(by: person))
        }
        let second = #expect(throws: ABError.self) { try lease.takeOver(owner: other, preTakeoverURL: "") }
        #expect(second?.code == .humanRequired)
        #expect(lease.isHeld(by: person))

        // `force` recovers a lease whose owner went away, with or without naming anyone.
        var orphaned = lease
        let step6 = try orphaned.release(owner: nil, force: true).forced
        #expect(step6)
        #expect(orphaned.state == .agentControl)
        var taken = lease
        let takenAway = try taken.release(owner: other, force: true)
        #expect(takenAway == ControlRelease(preTakeoverURL: "https://a.test/", forced: true))
        // The owner itself with `force` is an ordinary release.
        let step7 = try lease.release(owner: person, force: true).forced
        #expect(step7 == false)
    }

    @Test func releasingWithoutALeaseIsAnErrorAndARequestIsWithdrawnByAnyone() throws {
        var lease = ControlLease()
        let error = #expect(throws: ABError.self) { try lease.release(owner: .cli) }
        #expect(error?.code == .invalidArguments)

        lease.request(.humanRequested)
        let withdrawn = try lease.release(owner: nil)
        #expect(withdrawn == ControlRelease(preTakeoverURL: nil, forced: false))
        #expect(lease.state == .agentControl)
    }

    @Test func aGateReplacesAWeakerRequestButNothingReplacesAGateOrAPerson() throws {
        var lease = ControlLease()
        let step9 = lease.request(.agentRequested(nil))
        #expect(step9)
        let step10 = lease.request(.humanRequested)
        #expect(step10 == false)
        #expect(lease.state == .handoffRequested(.agentRequested(nil)))
        #expect(lease.pendingGate == nil)

        let step11 = lease.request(.gateDetected(Self.gate))
        #expect(step11)
        #expect(lease.pendingGate == Self.gate)
        let other = GateInfo(kind: .auth, marker: "data-ab-gate")
        let step12 = lease.request(.gateDetected(other))
        #expect(step12 == false)
        let step13 = lease.request(.agentRequested("again"))
        #expect(step13 == false)
        #expect(lease.pendingGate == Self.gate)

        try lease.takeOver(owner: .cli, preTakeoverURL: "")
        let step14 = lease.request(.gateDetected(other))
        #expect(step14 == false)
        #expect(lease.isHeld(by: .cli))
        #expect(lease.pendingGate == nil)
    }

    @Test func aClearedGateReturnsControlAndOnlyAGateRequestClears() {
        var lease = ControlLease()
        let step15 = lease.gateCleared()
        #expect(step15 == false)
        lease.request(.agentRequested("help"))
        let step16 = lease.gateCleared()
        #expect(step16 == false)
        #expect(lease.state == .handoffRequested(.agentRequested("help")))

        var gated = ControlLease()
        gated.request(.gateDetected(Self.gate))
        let step17 = gated.gateCleared()
        #expect(step17)
        #expect(gated.state == .agentControl)
    }

    /// Every state against every kind of command: the whole admission table.
    @Test func admissionTable() throws {
        var human = ControlLease()
        try human.takeOver(owner: .cli, preTakeoverURL: "")
        var asked = ControlLease()
        asked.request(.agentRequested(nil))
        var gated = ControlLease()
        gated.request(.gateDetected(Self.gate))

        for lease in [ControlLease(), asked, gated, human] {
            #expect(lease.admission(isMutating: false, actsOnPage: false) == .proceed)
            #expect(lease.admission(isMutating: false, actsOnPage: true) == .proceed)
        }
        for lease in [ControlLease(), asked] {
            #expect(lease.admission(isMutating: true, actsOnPage: false) == .proceed)
            #expect(lease.admission(isMutating: true, actsOnPage: true) == .proceed)
        }
        // A gate lets the agent leave the page, and nothing more.
        #expect(gated.admission(isMutating: true, actsOnPage: false) == .proceed)
        #expect(gated.admission(isMutating: true, actsOnPage: true) == .refuse(Self.gate))
        #expect(human.admission(isMutating: true, actsOnPage: false) == .waitForAgent)
        #expect(human.admission(isMutating: true, actsOnPage: true) == .waitForAgent)
    }

    @Test func humanRequiredErrorsExitWithCodeSevenAndNameTheGate() throws {
        let session = try SessionID("work")
        let gated = ControlLease.humanRequired(.handoffRequested(.gateDetected(Self.gate)), session: session)
        #expect(gated.code == .humanRequired)
        #expect(gated.code.exitCode.rawValue == 7)
        #expect(gated.retryable == false)
        #expect(gated.details?["gate"] == "captcha")
        #expect(gated.details?["marker"] == "data-ab-gate")
        #expect(gated.details?["control"] == "handoffRequested")
        #expect(gated.hint?.contains("takeover") == true)

        let held = ControlLease.humanRequired(.humanControl(owner: .cli, preTakeoverURL: "https://secret.test/"), session: session)
        #expect(held.code.exitCode.rawValue == 7)
        #expect(held.retryable)
        #expect(held.details?["control"] == "humanControl")
        // Neither the owner token nor the URL of the takeover is in the error.
        let rendered = "\(held.message) \(held.hint ?? "") \(held.details ?? [:])"
        #expect(!rendered.contains("secret.test"))
        #expect(held.details?["owner"] == nil)
    }

    @Test func ownerTokensAreValidatedAtTheBoundary() throws {
        #expect(ControlOwner.cli.ownerToken == "cli")
        #expect(try ControlOwner("tui-4.2_A").description == "tui-4.2_A")
        #expect(try ControlOwner(String(repeating: "a", count: 64)).ownerToken.count == 64)
        for bad in ["", " ", "a b", "a/b", "ü", "a\n", String(repeating: "a", count: 65)] {
            let error = #expect(throws: ABError.self) { try ControlOwner(bad) }
            #expect(error?.code == .invalidArguments, "\(bad.debugDescription)")
        }
    }

    @Test func stateAndReasonNamesAreStable() {
        #expect(ControlStateName.allCases.map(\.rawValue) == ["agentControl", "handoffRequested", "humanControl"])
        #expect(ControlReason.agentRequested("x").name == "agentRequested")
        #expect(ControlReason.gateDetected(Self.gate).name == "gateDetected")
        #expect(ControlReason.humanRequested.name == "humanRequested")
        #expect(GateKind.allCases.map(\.rawValue) == ["captcha", "auth"])
        #expect(SessionEventKind.controlRequested.rawValue == "control.requested")
        #expect(SessionEventKind.controlTaken.rawValue == "control.taken")
        #expect(SessionEventKind.controlReleased.rawValue == "control.released")
        #expect(SessionEventKind.humanInput.rawValue == "control.humanInput")
    }
}
