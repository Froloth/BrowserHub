import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

/// `session open --headed`, the session journal, `session resume`, and `session relaunch` through the real
/// CLI and daemon. Only the stand-in browser runs headed, so no test opens a window.
@Suite(.serialized)
struct SessionLifecycleEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private static func paths(_ cli: CLI) throws -> AppPaths {
        try AppPaths.resolve(environment: ["FROLOTH_BROWSER_HOME": cli.home], userHome: "/nonexistent")
    }

    private static func journal(_ cli: CLI, _ session: String) throws -> SessionJournal? {
        let id = try SessionID(session)
        let path = SessionJournal.path(in: try paths(cli), session: id)
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try SessionJournal.decode(Array(data), expecting: id)
    }

    private static func restored(_ result: CLI.Result) throws -> SessionRestoreResult {
        #expect(result.status == 0, "stdout: \(result.stdout) stderr: \(result.stderr)")
        return try #require(try result.envelope().data).decode(SessionRestoreResult.self)
    }

    @Test func headedJournalSurvivesTheDaemonAndResumes() throws {
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        let opened = try cli.run("session", "open", "--session", "work", "--profile", "work", "--headed", "--json")
        #expect(opened.status == 0, "stderr: \(opened.stderr)")
        let session = try #require(try opened.envelope().data).decode(SessionOpenResult.self).session
        #expect(session.browser.headless == false)
        #expect(try cli.run("session", "list").stdout.contains("headed profile work"))

        let path = SessionJournal.path(in: try Self.paths(cli), session: try SessionID("work"))
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let written = try #require(try Self.journal(cli, "work"))
        #expect(written.headless == false)
        #expect(written.profile == (try ProfileName("work")))

        let running = try Self.restored(try cli.run("session", "resume", "work", "--json"))
        #expect(running.restored == false)
        #expect(try cli.run("daemon", "stop").status == 0)
        let directory = try Self.paths(cli).sessionDirectory(try SessionID("work"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory) == ["state.json"])

        let resumed = try Self.restored(try cli.run("session", "resume", "work", "--json"))
        #expect(resumed.restored)
        #expect(resumed.session.browser.headless == false)
        #expect(resumed.session.profile == (try ProfileName("work")))
        #expect(resumed.session.browser.pid != session.browser.pid)
    }

    @Test func modesAreCheckedAndOnlyJournaledSessionsResume() throws {
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        let unknown = try cli.run("session", "resume", "nobody", "--json")
        #expect(unknown.status == ExitCode.session.rawValue, "\(unknown.stdout)")
        #expect(try cli.run("session", "relaunch").status == ExitCode.session.rawValue)
        #expect(try cli.run("session", "resume", "--headed", "--headless").status == ExitCode.usage.rawValue)

        #expect(try cli.run("session", "open").status == 0)
        #expect(try Self.journal(cli, "default")?.profile == nil)
        let mismatch = try cli.run("session", "open", "--headed", "--json")
        #expect(mismatch.status == ExitCode.usage.rawValue)
        #expect(try mismatch.envelope().error?.hint?.contains("session relaunch --headed") == true)
        #expect(try cli.run("session", "open").status == 0)

        #expect(try cli.run("daemon", "stop").status == 0)
        #expect(try Self.journal(cli, "default") == nil)
        #expect(try cli.run("session", "resume", "--json").status == ExitCode.session.rawValue)
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func relaunchKeepsCookiesAndTabs() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI()
        defer { cli.cleanUp() }
        let state = server.url("/state.html")
        let telemetry = server.url("/telemetry.html")
        #expect(try cli.run("open", state).status == 0)
        #expect(try cli.run("cookie", "set", "theme", "dark").status == 0)
        #expect(try cli.run("tab", "new", telemetry).status == 0)
        #expect(try cli.run("tab", "switch", "t1").status == 0)
        let journaled = try #require(try Self.journal(cli, "default"))
        #expect(journaled.tabs.map(\.url) == [state, telemetry])
        #expect(journaled.activeTab == .first)
        let before = try #require(try cli.run("session", "list", "--json").envelope().data)
            .decode(SessionListResult.self).sessions.first?.browser.pid

        let relaunched = try Self.restored(try cli.run("session", "relaunch", "--headless", "--json"))
        #expect(relaunched.session.browser.pid != before)
        #expect(relaunched.session.browser.headless)
        #expect((relaunched.cookies ?? 0) >= 2)
        #expect(relaunched.tabs.map(\.url) == [state, telemetry])
        #expect(relaunched.tabs.map(\.active) == [true, false])

        let cookies = try #require(try cli.run("cookie", "list", "--show-values", "--json").envelope().data)
            .decode(CookieListResult.self).cookies
        let token = try #require(cookies.first { $0.name == "server_token" })
        #expect(token.value == "srv-secret-42")
        #expect(token.expires == nil)
        #expect(try cli.run("eval", "document.cookie").stdout == "theme=dark\n")
        #expect(try Self.journal(cli, "default")?.tabs.map(\.url) == [state, telemetry])
        let events = try cli.run("events", "--kinds", "sessionRelaunched").stdout
        #expect(events.contains("sessionRelaunched"))
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aNamedProfileResumesItsTabsAfterTheDaemonStops() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI()
        defer { cli.cleanUp() }
        let state = server.url("/state.html")
        let telemetry = server.url("/telemetry.html")
        #expect(try cli.run("session", "open", "--session", "work", "--profile", "work").status == 0)
        #expect(try cli.run("open", state, "--session", "work").status == 0)
        #expect(try cli.run("tab", "new", telemetry, "--session", "work").status == 0)
        #expect(try cli.run("daemon", "stop").status == 0)

        let resumed = try Self.restored(try cli.run("session", "resume", "work", "--json"))
        #expect(resumed.restored)
        #expect(resumed.session.browser.headless)
        #expect(resumed.tabs.map(\.url) == [state, telemetry])
        #expect(resumed.tabs.map(\.active) == [false, true])
        #expect(resumed.skipped.isEmpty)
        let listed = try cli.run("tab", "list", "--session", "work")
        #expect(listed.stdout.contains("* t2 \(telemetry)"))
    }
}
