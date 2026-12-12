import ABCore
import Testing

@Suite struct SessionJournalTests {
    private static func tab(_ number: Int, _ url: String) throws -> JournalTabEntry {
        JournalTabEntry(id: try TabID(number: number), url: url, title: "tab \(number)")
    }

    private static func journal(_ urls: [String], active: Int?) throws -> SessionJournal {
        var journal = SessionJournal(
            session: try SessionID("work"), headless: false, profile: try ProfileName("work"),
            policy: PolicyConfig(denyDomains: ["blocked.test"]),
            tabs: try urls.enumerated().map { index, url in try tab(index + 1, url) })
        journal.activeTab = try active.map { number throws(ABError) in try TabID(number: number) }
        journal.updatedAtEpochSeconds = 1_700_000_000
        return journal
    }

    @Test func roundTripsAndChecksVersionAndSession() throws {
        let journal = try Self.journal(["https://example.test/a", "about:blank"], active: 2)
        let bytes = try journal.encoded()
        #expect(try SessionJournal.decode(bytes, expecting: try SessionID("work")) == journal)

        let other = #expect(throws: ABError.self) { try SessionJournal.decode(bytes, expecting: try SessionID("x")) }
        #expect(other?.code == .internalError)

        var future = journal
        future.version = SessionJournal.currentVersion + 1
        let version = #expect(throws: ABError.self) {
            try SessionJournal.decode(try future.encoded(), expecting: try SessionID("work"))
        }
        #expect(version?.message.contains("version") == true)
        #expect(throws: ABError.self) { try SessionJournal.decode(Array("{}".utf8), expecting: try SessionID("work")) }
    }

    @Test func livesInTheSessionDirectory() throws {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/tmp/ab-home"], userHome: "/nonexistent")
        let session = try SessionID("work")
        #expect(SessionJournal.path(in: paths, session: session) == paths.sessionDirectory(session) + "/state.json")
    }

    @Test func restorePlanKeepsTabPositionsAndSkipsWhatCannotBeOpened() throws {
        let journal = try Self.journal(
            ["https://example.test/a", "https://blocked.test/", "file:///etc/passwd", "about:blank", "http://b.test/"],
            active: 5)
        let plan = journal.restorePlan(policy: try PolicyEngine(journal.policy))
        #expect(plan.urls == ["https://example.test/a", "about:blank", "about:blank", "about:blank", "http://b.test/"])
        #expect(plan.activeIndex == 4)
        #expect(plan.skipped == ["https://blocked.test/", "file:///etc/passwd"])

        let permissive = journal.restorePlan(policy: .permissive)
        #expect(permissive.urls[1] == "https://blocked.test/")
    }

    @Test func restorePlanOfAnEmptyOrUnknownActiveTab() throws {
        let empty = try Self.journal([], active: nil).restorePlan(policy: .permissive)
        #expect(empty == RestorePlan(urls: ["about:blank"], activeIndex: 0))
        let unknown = try Self.journal(["https://example.test/"], active: 9).restorePlan(policy: .permissive)
        #expect(unknown.activeIndex == 0)
        #expect(RestorePlan(urls: [], activeIndex: 3).urls == ["about:blank"])
        #expect(RestorePlan(urls: ["about:blank", "about:blank"], activeIndex: 5).activeIndex == 0)
    }
}
