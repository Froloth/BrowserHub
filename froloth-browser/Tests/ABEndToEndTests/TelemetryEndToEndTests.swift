import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

/// Network and console inspection, interception, emulation, and session events through the real CLI and daemon.
@Suite(.serialized)
struct TelemetryEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private func withServer(_ body: (FixtureServer) async throws -> Void) async throws {
        let server = try await FixtureServer.start(group: Self.group)
        do {
            try await body(server)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    private static func events(in output: String) throws -> [SessionEvent] {
        try output.split(separator: "\n").map { line in
            try JSONCoding.decode(SessionEvent.self, from: Array(line.utf8))
        }
    }

    @Test(arguments: TestBrowser.available)
    func eventCommandsAndUsageErrorsWorkWithAnyBrowser(browser: TestBrowser) throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        let notOpen = try cli.run("events", "--json")
        #expect(notOpen.status == ExitCode.session.rawValue, "\(notOpen.stdout) \(notOpen.stderr)")
        #expect(try cli.run("session", "open").status == 0)

        let listed = try cli.run("events")
        #expect(listed.status == 0, "stderr: \(listed.stderr)")
        let opened = try Self.events(in: listed.stdout)
        #expect(opened.map(\.kind) == [.sessionOpened])
        #expect(opened.first?.seq == 1)
        #expect(opened.first?.headless == true)
        let envelope = try #require(try cli.run("events", "--json").envelope().data).decode(EventsListResult.self)
        #expect(envelope.nextSeq == 2)
        #expect(try cli.run("events", "--since", "1").stdout.isEmpty)

        let replay = try cli.run("events", "--watch", "--since", "0", "--max-events", "1")
        #expect(replay.status == 0, "stderr: \(replay.stderr)")
        #expect(try Self.events(in: replay.stdout).map(\.seq) == [1])
        let quiet = try cli.run("events", "--watch", "--timeout-ms", "300")
        #expect(quiet.status == 0, "stderr: \(quiet.stderr)")
        #expect(quiet.stdout.isEmpty)

        let usageCases: [[String]] = [
            ["events", "--kinds", "bogus"],
            ["events", "--max-events", "1"],
            ["events", "--watch", "--limit", "3"],
            ["events", "--watch", "--timeout-ms", "0"],
            ["route", "add", "*", "--action", "explode"],
            ["route", "add", "*", "--action", "block", "--status", "200"],
            ["route", "add", "*", "--action", "mock", "--header", "NoColon"],
            ["emulate", "viewport", "0", "10"],
            ["emulate", "viewport", "10", "10", "--scale", "0"],
            ["network", "list", "--limit", "0"],
            ["console", "list", "--level", "fatal"]
        ]
        for arguments in usageCases {
            let result = try cli.run(arguments + ["--json"])
            #expect(result.status == ExitCode.usage.rawValue, "\(arguments): \(result.stdout) \(result.stderr)")
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func networkAndConsoleAreInspectedWithSecretsRedacted() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/telemetry.html")).status == 0)
            #expect(try cli.run("click", "css=#fetch").status == 0)
            #expect(try cli.run("wait", "--text", "200 {").status == 0)

            let json = try cli.run("network", "list", "--url", "/api/data", "--json")
            #expect(json.status == 0, "stderr: \(json.stderr)")
            #expect(!json.stdout.contains("secret-token-123"))
            #expect(!json.stdout.contains("sess-789"))
            let masked = try #require(try json.envelope().data).decode(NetworkListResult.self)
            #expect(!masked.sensitiveShown)
            let record = try #require(masked.records.last)
            #expect(record.requestHeaders.first { $0.name == "Authorization" }?.value == "[REDACTED]")
            let shown = try cli.run("network", "list", "--url", "/api/data", "--show-sensitive", "--json")
            #expect(shown.stdout.contains("Bearer secret-token-123"))

            let text = try cli.run("network", "list", "--status", "200")
            #expect(text.stdout.contains("200 GET \(server.url("/telemetry.html")) Document"), "\(text.stdout)")
            #expect(text.stdout.contains("200 GET \(server.url("/api/data")) Fetch"), "\(text.stdout)")
            let newest = try cli.run("network", "list", "--limit", "1", "--url", "/api/")
            #expect(newest.stdout.split(separator: "\n").count == 1)

            #expect(try cli.run("console", "capture", "on").stdout.hasPrefix("console capture on for t1"))
            let warning = try cli.run("console", "list", "--level", "warning")
            let page = server.url("/telemetry.html")
            #expect(warning.stdout.hasPrefix("[warning] careful (\(page):"), "\(warning.stdout)")
            #expect(try cli.run("console", "list").stdout.contains("[error] loaded 200"))
            #expect(try cli.run("console", "clear").stdout.hasPrefix("removed "))
            #expect(try cli.run("console", "list").stdout == "no console messages\n")
            #expect(try cli.run("network", "clear").status == 0)
            #expect(try cli.run("network", "list").stdout == "no requests\n")
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func routesAndEmulationChangeWhatThePageSees() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/telemetry.html")).status == 0)
            let originalWidth = try cli.run("eval", "window.innerWidth").stdout.trimmingCharacters(in: .newlines)
            let fetchScript = "fetch('/api/data').then(async r => r.status + ':' + await r.text(), () => 'blocked')"

            let added = try cli.run(
                "route", "add", "*/api/data*", "--action", "mock", "--status", "202", "--body", "mocked",
                "--header", "X-A:1")
            #expect(added.stdout == "added r1 mock */api/data* status=202 hits=0\n", "\(added.stderr)")
            #expect(try cli.run("eval", fetchScript).stdout == "202:mocked\n")
            #expect(try cli.run("route", "list").stdout == "r1 mock */api/data* status=202 hits=1\n")
            #expect(try cli.run("route", "add", "*", "--action", "block").status == 0)
            #expect(try cli.run("route", "remove", "r1").stdout.hasPrefix("removed r1 mock"))
            #expect(try cli.run("eval", fetchScript).stdout == "blocked\n")
            #expect(try cli.run("route", "remove", "r1", "--json").status == ExitCode.targetNotFound.rawValue)
            #expect(try cli.run("route", "clear").stdout == "removed 1 routes from t1\n")
            #expect(try cli.run("eval", fetchScript).stdout == "200:{\"ok\":true}\n")

            #expect(try cli.run("emulate", "viewport", "400", "300", "--scale", "2").stdout
                == "viewport 400x300 scale=2.0 on t1\n")
            #expect(try cli.run("eval", "window.innerWidth + 'x' + devicePixelRatio").stdout == "400x2\n")
            #expect(try cli.run("emulate", "ua", "FrolothBrowserE2E/1.0").status == 0)
            #expect(try cli.run("eval", "navigator.userAgent").stdout == "FrolothBrowserE2E/1.0\n")
            #expect(try cli.run("emulate", "reset").stdout == "removed 2 overrides from t1\n")
            let restored = try cli.run("wait", "--fn", "window.innerWidth === \(originalWidth)", "--timeout-ms", "5000")
            #expect(restored.status == 0, "stderr: \(restored.stderr)")
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func eventsWatchStreamsNewEventsAsNDJSON() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/inner.html")).status == 0)
            let before = try #require(try cli.run("events", "--json").envelope().data).decode(EventsListResult.self)

            // `--since` replays whatever happens before the watcher is connected, so nothing is missed.
            let watch = Task { @Sendable in
                try await cli.runAsync([
                    "events", "--watch", "--since", String(before.nextSeq - 1),
                    "--kinds", "navigated,actionCompleted,tabOpened", "--max-events", "3", "--timeout-ms", "30000"
                ])
            }
            #expect(try cli.run("open", server.url("/telemetry.html")).status == 0)
            #expect(try cli.run("click", "css=#fetch").status == 0)
            #expect(try cli.run("tab", "new", server.url("/inner.html")).status == 0)
            let streamed = try await watch.value
            #expect(streamed.status == 0, "stderr: \(streamed.stderr)")
            let events = try Self.events(in: streamed.stdout)
            #expect(events.map(\.kind) == [.navigated, .actionCompleted, .tabOpened], "\(streamed.stdout)")
            #expect(events.map(\.seq) == events.map(\.seq).sorted())
            #expect(events.allSatisfy { $0.seq >= before.nextSeq })
            #expect(events.first?.url == server.url("/telemetry.html"))
            #expect(events.last?.tab == (try TabID(parsing: "t2")))

            #expect(try cli.run("console", "capture", "on", "--tab", "t1").status == 0)
            let console = try Self.events(in: try cli.run("events", "--kinds", "consoleAdded").stdout)
            #expect(console.contains { $0.console?.text == "telemetry ready 42" })
            let network = try cli.run("events", "--kinds", "networkRecorded")
            #expect(network.stdout.contains("/api/data"))
            #expect(!network.stdout.contains("secret-token-123"))
        }
    }
}
