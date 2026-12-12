import ABCore
import ABSystem
import Foundation
import Testing

@testable import ABDaemon

@Suite struct JournalStoreTests {
    private static func makeHome() throws -> AppPaths {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-journal-\(UUID().uuidString.prefix(8))").path
        let paths = try AppPaths.resolve(environment: ["FROLOTH_BROWSER_HOME": home], userHome: "/nonexistent")
        try FileManager.default.createDirectory(atPath: paths.sessionsDirectory, withIntermediateDirectories: true)
        return paths
    }

    private static func journal(_ session: String, profile: String?, url: String) throws -> SessionJournal {
        var journal = SessionJournal(
            session: try SessionID(session), headless: true, profile: try profile.map { try ProfileName($0) },
            tabs: [JournalTabEntry(id: .first, url: url)])
        journal.activeTab = .first
        return journal
    }

    private static func mode(of path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    @Test func writesPrivatelyAndReplacesWholeFiles() throws {
        let paths = try Self.makeHome()
        defer { try? FileManager.default.removeItem(atPath: paths.home) }
        let session = try SessionID("work")
        try FileManager.default.createDirectory(
            atPath: paths.sessionDirectory(session), withIntermediateDirectories: true)
        #expect(JournalStore.read(session, paths: paths) == nil)

        let first = try Self.journal("work", profile: "work", url: "https://a.test/")
        try JournalStore.write(first, paths: paths)
        let path = SessionJournal.path(in: paths, session: session)
        #expect(try Self.mode(of: path) == 0o600)
        #expect(JournalStore.read(session, paths: paths) == first)

        let second = try Self.journal("work", profile: "work", url: "https://b.test/")
        try JournalStore.write(second, paths: paths)
        #expect(try Self.mode(of: path) == 0o600)
        #expect(JournalStore.read(session, paths: paths) == second)
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.sessionDirectory(session))
        #expect(names == ["state.json"])

        try Data("{not json".utf8).write(to: URL(fileURLWithPath: path))
        #expect(JournalStore.read(session, paths: paths) == nil)
        #expect(JournalStore.read(try SessionID("other"), paths: paths) == nil)
    }

    @Test func aMissingSessionDirectoryFailsTheWrite() throws {
        let paths = try Self.makeHome()
        defer { try? FileManager.default.removeItem(atPath: paths.home) }
        let error = #expect(throws: ABError.self) {
            try JournalStore.write(try Self.journal("gone", profile: nil, url: "about:blank"), paths: paths)
        }
        #expect(error?.code == .internalError)
    }

    @Test func clearingKeepsOnlyTheJournalWhenAsked() throws {
        let paths = try Self.makeHome()
        defer { try? FileManager.default.removeItem(atPath: paths.home) }
        let manager = FileManager.default
        for name in ["named", "temporary", "no-journal"] {
            let directory = paths.sessionsDirectory + "/" + name
            try manager.createDirectory(atPath: directory + "/profile", withIntermediateDirectories: true)
            try Data("log".utf8).write(to: URL(fileURLWithPath: directory + "/browser.log"))
            if name != "no-journal" {
                try JournalStore.write(try Self.journal(name, profile: nil, url: "about:blank"), paths: paths)
            }
        }
        JournalStore.clearSessionDirectory(paths.sessionsDirectory + "/named", keepingJournal: true)
        JournalStore.clearSessionDirectory(paths.sessionsDirectory + "/temporary", keepingJournal: false)
        JournalStore.clearSessionDirectory(paths.sessionsDirectory + "/no-journal", keepingJournal: true)
        #expect(try manager.contentsOfDirectory(atPath: paths.sessionsDirectory) == ["named"])
        #expect(try manager.contentsOfDirectory(atPath: paths.sessionsDirectory + "/named") == ["state.json"])
    }

    @Test func theJanitorKeepsTheJournalsOfNamedProfilesOnly() async throws {
        let paths = try Self.makeHome()
        defer { try? FileManager.default.removeItem(atPath: paths.home) }
        let manager = FileManager.default
        let cases: [(name: String, profile: String?)] = [("named", "work"), ("temporary", nil), ("only-journal", "p")]
        for entry in cases {
            let directory = paths.sessionsDirectory + "/" + entry.name
            try manager.createDirectory(atPath: directory, withIntermediateDirectories: true)
            if entry.name != "only-journal" {
                try manager.createDirectory(atPath: directory + "/profile", withIntermediateDirectories: true)
            }
            try JournalStore.write(
                try Self.journal(entry.name, profile: entry.profile, url: "https://a.test/"), paths: paths)
        }
        // A journal copied from another session does not count.
        try manager.createDirectory(atPath: paths.sessionsDirectory + "/copied", withIntermediateDirectories: true)
        try manager.copyItem(
            atPath: paths.sessionsDirectory + "/named/state.json",
            toPath: paths.sessionsDirectory + "/copied/state.json")

        await Janitor.sweep(paths: paths) { message in Issue.record("unexpected: \(message)") }

        let left = try manager.contentsOfDirectory(atPath: paths.sessionsDirectory).sorted()
        #expect(left == ["named", "only-journal"])
        #expect(try manager.contentsOfDirectory(atPath: paths.sessionsDirectory + "/named") == ["state.json"])
        #expect(JournalStore.read(try SessionID("named"), paths: paths)?.profile == (try ProfileName("work")))
        #expect(JournalStore.read(try SessionID("only-journal"), paths: paths) != nil)
    }
}
