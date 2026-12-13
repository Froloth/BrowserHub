import ABCore
import Testing

@Suite struct BackendSessionTests {
    @Test func parsesBackendsPresentationsAndProfiles() throws {
        #expect(try BackendKind(parsing: "webkit") == .webkit)
        #expect(throws: ABError.self) { try BackendKind(parsing: "automated_chrome") }
        #expect(try Presentation(parsing: "offscreen") == .offscreen)
        #expect(try ProfileChoice(parsing: nil) == .privateContext)
        #expect(try ProfileChoice(parsing: "private") == .privateContext)
        #expect(try ProfileChoice(parsing: "work_1") == .named("work_1"))
        for bad in ["", "../x", "a b", String(repeating: "x", count: 33)] {
            #expect(throws: ABError.self) { try ProfileChoice(parsing: bad) }
        }
    }

    @Test func refsBindBackendSessionGenerationAndDocument() throws {
        let ref = try BackendRef(parsing: "webkit/live/g3/doc-1")
        #expect(ref.description == "webkit/live/g3/doc-1")
        #expect(ref.generation == "3")
        let current = { (session: String, generation: String?, document: String?) in
            ref.mismatch(backend: .webkit, session: session, generation: generation, currentDocument: document)
        }
        #expect(current("live", "3", "doc-1") == nil)
        #expect(current("other", "3", "doc-1")?.code == .staleRef)
        #expect(current("live", "4", "doc-1")?.code == .staleRef, "a takeover and handback alone make it stale")
        #expect(current("live", "3", "doc-2")?.code == .staleRef)
        #expect(current("live", "3", nil)?.code == .staleRef)
        #expect(current("live", nil, "doc-1")?.code == .staleRef)
        let otherBackend = ref.mismatch(backend: .chromium, session: "live", generation: "3", currentDocument: "doc-1")
        #expect(otherBackend?.code == .staleRef)
        #expect(ref.scopeMismatch(backend: .webkit, session: "live") == nil)
        #expect(ref.scopeMismatch(backend: .webkit, session: "x")?.code == .staleRef)
        let malformed = [
            "", "webkit/live/doc", "webkit/live/3/doc", "gecko/live/g1/d", "webkit//g1/d", "webkit/live/g/d",
            "webkit/live/g1/"
        ]
        for bad in malformed {
            #expect(throws: ABError.self) { try BackendRef(parsing: bad) }
        }
    }

    @Test func personControlRefusesWritesAndPrivateReadsOnly() throws {
        var control = BackendControl()
        #expect(control.admission(of: "click", session: "live") == nil)
        #expect(try control.take(owner: "tui-1"))
        #expect(control.generation == 1)
        for action in ["click", "fill", "key", "navigate", "js", "page", "screenshot", "cookies", "wait"] {
            #expect(control.admission(of: action, session: "live")?.code == .humanRequired)
        }
        #expect(control.admission(of: "tabs", session: "live") == nil)
        #expect(try !control.take(owner: "tui-1"))
        #expect(throws: ABError.self) { try control.take(owner: "agent") }
    }

    @Test func onlyTheOwnerReleasesUnlessForced() throws {
        var control = BackendControl()
        try control.take(owner: "tui-1")
        #expect(throws: ABError.self) { try control.release(owner: "agent") }
        #expect(control.isHuman)
        try control.release(owner: "tui-1")
        #expect(!control.isHuman)
        #expect(control.generation == 2)
        #expect(throws: ABError.self) { try control.release(owner: "tui-1") }
        try control.take(owner: "gone")
        try control.release(owner: "terminal", force: true)
        #expect(control.generation == 4)
    }

    @Test func writesThatWaitedAcrossAHandoffAreRefused() throws {
        var control = BackendControl()
        let arrival = control.generation
        try control.take(owner: "tui-1")
        try control.release(owner: "tui-1")
        #expect(control.intentionCheck(arrival: arrival, action: "click", session: "live")?.code == .staleRef)
        #expect(control.intentionCheck(arrival: arrival, action: "page", session: "live") == nil)
        #expect(control.intentionCheck(arrival: control.generation, action: "click", session: "live") == nil)
    }

    @Test func capabilityReportNamesGapsPerBackend() {
        #expect(BackendCapabilities.status("network", backend: .webkit, presentation: .visible) != .supported)
        #expect(BackendCapabilities.status("click", backend: .webkit, presentation: .visible) == .supported)
        if case .conditional = BackendCapabilities.status("click", backend: .webkit, presentation: .offscreen) {} else {
            Issue.record("offscreen input must be conditional")
        }
        #expect(BackendCapabilities.status("network", backend: .chromium, presentation: .offscreen) == .supported)
        #expect(BackendCapabilities.report(backend: .chromium, presentation: .offscreen).count == 21)
    }

    @Test func anOpenSessionKeepsItsPresentation() {
        #expect(Presentation(headless: true) == .offscreen)
        #expect(Presentation(headless: false) == .visible)
        #expect(Presentation.mismatch(requested: nil, open: .offscreen, backend: .chromium, session: "live") == nil)
        let same = Presentation.mismatch(requested: .offscreen, open: .offscreen, backend: .chromium, session: "live")
        #expect(same == nil)
        let refusal = Presentation.mismatch(requested: .visible, open: .offscreen, backend: .chromium, session: "live")
        #expect(refusal?.code == .invalidArguments)
        #expect(refusal?.message == "chromium session live is offscreen, not visible")
    }

    @Test func aSessionDefaultsToItsOwnPersistentProfile() throws {
        let live = ProfileChoice.sessionDefault("live")
        #expect(live == .named("bh-auto-247610f4dedd4ab7247d07db"))
        guard case .named(let name) = live else { Issue.record("not named"); return }
        #expect(name.hasPrefix("bh-auto-") && name.utf8.count == 32)
        #expect(name == name.lowercased())
        #expect(live == ProfileChoice.sessionDefault("live"))
        #expect(live != ProfileChoice.sessionDefault("Live"))
        #expect(ProfileChoice.sessionDefault("private") != .privateContext)
        #expect(throws: ABError.self) { try ProfileChoice(parsing: name) }
        #expect(throws: ABError.self) { try ProfileChoice(parsing: "BH-AUTO-x") }
        #expect(try ProfileChoice(parsing: "live") == .named("live"))
    }
}
