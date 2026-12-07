import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

/// The frozen schema, HAR export, Chromium tracing, and redacted recording and replay through the real CLI.
@Suite(.serialized)
struct DiagnosticsAndReplayEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private static let secret = "correct-horse-battery-staple"

    private struct RefusalCase {
        var name: String
        var body: String
        var message: String

        init(_ name: String, _ body: String, _ message: String) {
            self.name = name
            self.body = body
            self.message = message
        }
    }

    private static var schemaFixture: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/schema-v1.json")
    }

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

    private static func write(_ text: String, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func permissions(of path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private static func contents(of path: String) throws -> String {
        try String(contentsOfFile: path, encoding: .utf8)
    }

    @Test func schemaOutputMatchesTheFrozenFixtureByteForByte() throws {
        let cli = CLI()
        defer { cli.cleanUp() }
        let result = try cli.run("schema")
        #expect(result.status == 0, "stderr: \(result.stderr)")
        let fixture = try Data(contentsOf: Self.schemaFixture)
        #expect(
            Data(result.stdout.utf8) == fixture,
            "regenerate with `froloth-browser schema > Tests/Fixtures/schema-v1.json`")
        let envelope = try cli.run("schema", "--json").envelope()
        #expect(envelope.ok)
        #expect(envelope.data?["schemaVersion"] == 1)
        #expect(envelope.data?["commands"]?.arrayValue?.count == CommandCatalog.all.count)
    }

    /// Every step is checked before the first one runs, so no browser is needed to see a replay refused.
    @Test func replayRefusesMissingSecretsWithheldValuesAndBadFiles() throws {
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        let open = #"{"method":"page.open","url":"https://example.test/"}"#
        let cases: [RefusalCase] = [
            RefusalCase(
                "env",
                #"{"version":1,"steps":[\#(open),{"method":"page.fill","target":"css=#pw","#
                    + #""secretEnv":"AB_E2E_UNSET_SECRET","redacted":true}]}"#,
                "AB_E2E_UNSET_SECRET"),
            RefusalCase(
                "withheld", #"{"version":1,"steps":[{"method":"page.fill","target":"css=#pw","redacted":true}]}"#,
                "cannot be replayed"),
            RefusalCase(
                "typed", #"{"version":1,"steps":[{"method":"page.type","target":"css=#pw","redacted":true}]}"#,
                "cannot be replayed"),
            RefusalCase(
                "human", #"{"version":1,"steps":[{"method":"control.humanInput","redacted":true}]}"#,
                "a person acted here"),
            RefusalCase("eval", #"{"version":1,"steps":[{"method":"page.eval"}]}"#, "cannot replay"),
            RefusalCase("unknown", #"{"version":1,"steps":[{"method":"page.bogus"}]}"#, "unknown method page.bogus"),
            RefusalCase("version", #"{"version":2,"steps":[]}"#, "unsupported recording version 2")
        ]
        for refusal in cases {
            let path = cli.home + "/recordings/\(refusal.name).json"
            try Self.write(refusal.body, to: path)
            let result = try cli.run("replay", path, "--json")
            #expect(result.status == ExitCode.usage.rawValue, "\(refusal.name): \(result.stdout) \(result.stderr)")
            let error = try result.envelope().error
            #expect(error?.code == .invalidArguments, "\(refusal.name)")
            #expect(error?.message.contains(refusal.message) == true, "\(refusal.name): \(error?.message ?? "")")
        }
        let missing = try cli.run("replay", cli.home + "/recordings/missing.json", "--json")
        #expect(missing.status == ExitCode.usage.rawValue)
        // Nothing ran, so no daemon was started.
        #expect(try cli.run("daemon", "status").stdout == "not running\n")
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aRecordedLoginKeepsTheSecretOutAndReplaysFromTheEnvironment() async throws {
        try await withServer { server in
            var cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            cli.extraEnvironment["AB_E2E_SECRET"] = Self.secret
            let path = try Self.recordLogin(cli, server: server)
            try Self.replayLogin(from: path, cli, server: server)
        }
    }

    /// Records a login whose password comes from `AB_E2E_SECRET`. Returns the recording path.
    private static func recordLogin(_ cli: CLI, server: FixtureServer) throws -> String {
        #expect(try cli.run("session", "open").status == 0)
        #expect(try cli.run("record", "start").stdout == "recording default\n")
        #expect(try cli.run("open", server.url("/login")).status == 0)
        #expect(try cli.run("fill", "css=input[name=email]", "agent@example.test").status == 0)
        let filled = try cli.run("fill", "css=input[name=password]", "--secret-env", "AB_E2E_SECRET")
        #expect(filled.status == 0, "stderr: \(filled.stderr)")
        #expect(try cli.run("press", "Enter", "--target", "css=input[name=password]").status == 0)
        #expect(try cli.run("get", "url").stdout == server.url("/dashboard") + "\n")
        #expect(try cli.run("record", "status").stdout == "default recording, 4 step(s)\n")

        let path = cli.home + "/out/login.json"
        let stopped = try cli.run("record", "stop", "--path", path, "--json")
        #expect(stopped.status == 0, "stderr: \(stopped.stderr)")
        let result = try #require(try stopped.envelope().data).decode(RecordStopResult.self)
        #expect(result.steps == 4)
        #expect(result.redactedSteps == 1)
        let saved = try contents(of: path)
        #expect(!saved.contains("correct-horse"))
        #expect(saved.contains(#""secretEnv":"AB_E2E_SECRET""#))
        #expect(try permissions(of: path) == 0o600)
        let recording = try ActionRecording.decode(Array(saved.utf8))
        #expect(recording.steps.map(\.method) == ["page.open", "page.fill", "page.fill", "page.press"])
        #expect(try cli.run("record", "status").stdout == "default not recording\n")
        return path
    }

    /// Replays the login without the variable (refused before anything runs) and with it (logged in).
    private static func replayLogin(from path: String, _ cli: CLI, server: FixtureServer) throws {
        var unset = cli
        unset.extraEnvironment["AB_E2E_SECRET"] = nil
        let refused = try unset.run(["replay", path, "--session", "replay2", "--json"])
        #expect(refused.status == ExitCode.usage.rawValue, "\(refused.stdout)")
        #expect(try refused.envelope().error?.message.contains("AB_E2E_SECRET") == true)
        #expect(!(try cli.run("session", "list").stdout.contains("replay2")))

        let replayed = try cli.run("replay", path, "--session", "replay1")
        #expect(replayed.status == 0, "stderr: \(replayed.stderr)")
        #expect(replayed.stdout == "replayed 4 step(s) in replay1\n")
        #expect(try cli.run("get", "url", "--session", "replay1").stdout == server.url("/dashboard") + "\n")

        for logPath in [cli.home + "/logs/daemon.log", cli.home + "/sessions/default/browser.log"]
        where FileManager.default.fileExists(atPath: logPath) {
            #expect(!(try contents(of: logPath)).contains("correct-horse"))
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func valuesTypedIntoPasswordFieldsAreWithheldEvenWithoutASecretFlag() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/login")).status == 0)
            #expect(try cli.run("record", "start").status == 0)
            #expect(try cli.run("fill", "css=input[name=email]", "agent@example.test").status == 0)
            #expect(try cli.run("fill", "css=input[name=password]", "plain-argv-password").status == 0)
            #expect(try cli.run("type", "css=input[name=password]", "typed-password").status == 0)
            #expect(try cli.run("fill", "text=Password", "label-password").status == 0)
            let path = cli.home + "/out/plain.json"
            let stopped = try #require(try cli.run("record", "stop", "--path", path, "--json").envelope().data)
                .decode(RecordStopResult.self)
            #expect(stopped.steps == 4)
            #expect(stopped.redactedSteps == 3)
            let saved = try Self.contents(of: path)
            for typed in ["plain-argv-password", "typed-password", "label-password"] {
                #expect(!saved.contains(typed), "leaked \(typed)")
            }
            #expect(saved.contains("agent@example.test"))
            let refused = try cli.run("replay", path, "--json")
            #expect(refused.status == ExitCode.usage.rawValue)
            #expect(try refused.envelope().error?.message.contains("step 2 (page.fill) cannot be replayed") == true)
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func harAndTraceFilesAreWrittenWithCredentialsRedacted() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/telemetry.html")).status == 0)
            let started = try cli.run("trace", "start", "--json")
            #expect(started.status == 0, "stderr: \(started.stderr)")
            #expect(try cli.run("trace", "start", "--json").status == ExitCode.usage.rawValue)
            #expect(try cli.run("click", "css=#fetch").status == 0)
            #expect(try cli.run("wait", "--text", "200 {").status == 0)
            try Self.checkHAR(cli, server: server)
            try Self.checkTrace(cli)
        }
    }

    private static func checkHAR(_ cli: CLI, server: FixtureServer) throws {
        let harPath = cli.home + "/out/page.har"
        let har = try cli.run("network", "har", "--path", harPath, "--json")
        #expect(har.status == 0, "stderr: \(har.stderr)")
        let harResult = try #require(try har.envelope().data).decode(NetworkHarResult.self)
        #expect(harResult.entries >= 2)
        #expect(!harResult.sensitiveShown)
        let harText = try contents(of: harPath)
        for credential in ["secret-token-123", "key-456", "sess-789"] {
            #expect(!harText.contains(credential), "leaked \(credential)")
        }
        #expect(harText.contains(server.url("/api/data")))
        #expect(try permissions(of: harPath) == 0o600)
        let document = try JSONCoding.decode(JSONValue.self, from: Array(harText.utf8))
        #expect(document["log"]?["version"] == "1.2")
        #expect(document["log"]?["creator"]?["name"] == "froloth-browser")

        let shown = try #require(try cli.run("network", "har", "--show-sensitive", "--json").envelope().data)
            .decode(NetworkHarResult.self)
        #expect(shown.path.hasPrefix(cli.home + "/artifacts/default/network-"))
        #expect(try contents(of: shown.path).contains("Bearer secret-token-123"))
        let escaping = try cli.run("network", "har", "--path", "/tmp/../etc/agent.har", "--json")
        #expect(escaping.status == ExitCode.policyBlocked.rawValue)
    }

    private static func checkTrace(_ cli: CLI) throws {
        let tracePath = cli.home + "/out/trace.json"
        let stopped = try cli.run("trace", "stop", "--path", tracePath, "--json")
        #expect(stopped.status == 0, "stderr: \(stopped.stderr)")
        let traceResult = try #require(try stopped.envelope().data).decode(TraceStopResult.self)
        #expect(traceResult.events > 0)
        let trace = try JSONCoding.decode(JSONValue.self, from: Array(try contents(of: tracePath).utf8))
        #expect(trace["traceEvents"]?.arrayValue?.count == traceResult.events)
        #expect(try permissions(of: tracePath) == 0o600)
        #expect(try cli.run("trace", "stop", "--json").status == ExitCode.usage.rawValue)
        // A second trace can start once the first one is done.
        #expect(try cli.run("trace", "start", "--categories", "toplevel").status == 0)
        #expect(try cli.run("trace", "stop").status == 0)
    }
}
