import ABCore
import ABProtocol
import Foundation
import Testing

private final class BundleToken {}

/// Runs the built `agent-browser` binary against a private home directory.
struct CLI {
    struct Result {
        var status: Int32
        var stdout: String
        var stderr: String

        /// The JSON envelope printed with `--json`.
        func envelope() throws -> CLIEnvelope {
            try JSONCoding.decode(CLIEnvelope.self, from: Array(stdout.utf8))
        }
    }

    let home: String
    /// Extra environment for every command. The daemon inherits it from the command that starts it.
    var extraEnvironment: [String: String] = [:]

    /// Directory that holds the built executables: the parent of the test bundle.
    static var productsDirectory: URL {
        #if os(macOS)
        Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        #else
        Bundle.main.bundleURL
        #endif
    }

    static var isBrowserAvailable: Bool {
        if let override = ProcessInfo.processInfo.environment["AGENT_BROWSER_CHROME"] {
            return FileManager.default.isExecutableFile(atPath: override)
        }
        return ["Google Chrome for Testing", "Google Chrome", "Chromium", "Microsoft Edge"].contains { name in
            FileManager.default.isExecutableFile(atPath: "/Applications/\(name).app/Contents/MacOS/\(name)")
        }
    }

    init() {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-e2e-\(UUID().uuidString.prefix(8))").path
    }

    func run(_ arguments: String...) throws -> Result {
        let process = Process()
        process.executableURL = Self.productsDirectory.appendingPathComponent("agent-browser")
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["AGENT_BROWSER_HOME"] = home
        environment["AGENT_BROWSER_SOCKET"] = nil
        environment["AGENT_BROWSER_SESSION"] = nil
        environment["AGENT_BROWSER_DAEMON_IDLE_SECONDS"] = nil
        environment.merge(extraEnvironment) { _, extra in extra }
        process.environment = environment
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(
            status: process.terminationStatus,
            stdout: String(decoding: output, as: UTF8.self),
            stderr: String(decoding: errors, as: UTF8.self))
    }

    /// Stops the daemon and removes the home directory.
    func cleanUp() {
        _ = try? run("daemon", "stop")
        try? FileManager.default.removeItem(atPath: home)
    }

    static func isAlive(pid: Int) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/kill")
        process.arguments = ["-0", String(pid)]
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) != nil && { process.waitUntilExit(); return process.terminationStatus == 0 }()
    }

    static func waitUntilGone(pid: Int, within limit: Duration) async -> Duration? {
        let clock = ContinuousClock()
        let started = clock.now
        while clock.now - started < limit {
            if !isAlive(pid: pid) { return clock.now - started }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

@Suite(.serialized)
struct CommandLineContractTests {
    @Test func helpExitsZero() throws {
        let result = try CLI().run("--help")
        #expect(result.status == 0)
        #expect(result.stdout.contains("USAGE: agent-browser"))
    }

    @Test func unknownCommandIsAUsageError() throws {
        let result = try CLI().run("no-such-command")
        #expect(result.status == ExitCode.usage.rawValue)
        #expect(result.stdout.isEmpty)
    }

    @Test func invalidSessionNameIsAUsageErrorInTheEnvelope() throws {
        let cli = CLI()
        defer { cli.cleanUp() }
        let result = try cli.run("session", "close", "--session", "../escape", "--json")
        #expect(result.status == ExitCode.usage.rawValue)
        let envelope = try result.envelope()
        #expect(envelope.ok == false)
        #expect(envelope.command == "session close")
        #expect(envelope.error?.code == .invalidArguments)
    }

    @Test func readOnlyCommandsDoNotStartTheDaemon() throws {
        let cli = CLI()
        defer { cli.cleanUp() }
        let status = try cli.run("daemon", "status", "--json")
        #expect(status.status == 0)
        #expect(try status.envelope().data == ["running": false])
        #expect(try cli.run("session", "list", "--json").envelope().data == ["sessions": []])
        #expect(try cli.run("daemon", "stop", "--json").envelope().data == ["stopped": false])
        #expect(!FileManager.default.fileExists(atPath: cli.home + "/run/daemon.sock"))

        let close = try cli.run("session", "close", "--json")
        #expect(close.status == ExitCode.session.rawValue)
        #expect(try close.envelope().error?.code == .sessionNotFound)
    }
}

@Suite(.serialized)
struct DaemonLifecycleTests {
    @Test func aMissingBrowserIsReportedWithExitCode9() throws {
        var cli = CLI()
        cli.extraEnvironment = ["AGENT_BROWSER_CHROME": cli.home + "/no-such-browser"]
        defer { cli.cleanUp() }
        let result = try cli.run("session", "open", "--json")
        #expect(result.status == ExitCode.browser.rawValue)
        let error = try #require(try result.envelope().error)
        #expect(error.code == .browserNotFound)
        // The failed launch leaves no session behind.
        #expect(try cli.run("session", "list", "--json").envelope().data == ["sessions": []])
    }

    @Test func anIdleDaemonExitsOnItsOwn() async throws {
        var cli = CLI()
        cli.extraEnvironment = [
            "AGENT_BROWSER_CHROME": cli.home + "/no-such-browser", "AGENT_BROWSER_DAEMON_IDLE_SECONDS": "1",
        ]
        defer { cli.cleanUp() }
        // Starts the daemon without needing a browser.
        _ = try cli.run("session", "open", "--json")
        let started = try #require(try cli.run("daemon", "status", "--json").envelope().data)
        #expect(started["running"] == true)
        let pid = try #require(started["daemon"]?["pid"]?.intValue)
        #expect(await CLI.waitUntilGone(pid: pid, within: .seconds(15)) != nil)
        #expect(try cli.run("daemon", "status", "--json").envelope().data == ["running": false])
    }

    @Test func anInvalidIdleSettingKeepsTheDaemonFromStarting() throws {
        var cli = CLI()
        cli.extraEnvironment = ["AGENT_BROWSER_DAEMON_IDLE_SECONDS": "soon"]
        defer { cli.cleanUp() }
        let result = try cli.run("session", "open", "--json")
        #expect(result.status == ExitCode.daemon.rawValue)
        #expect(try result.envelope().error?.code == .daemonUnreachable)
    }
}

@Suite(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"), .serialized)
struct EndToEndTests {
    @Test func sessionLifecycleThroughTheCLI() async throws {
        let cli = CLI()
        defer { cli.cleanUp() }

        let opened = try cli.run("session", "open", "--session", "e2e", "--json")
        #expect(opened.status == 0, "stderr: \(opened.stderr)")
        let first = try #require(try opened.envelope().data).decode(SessionOpenResult.self)
        #expect(first.created)
        #expect(first.session.id.rawValue == "e2e")
        #expect(first.session.state == .running)
        #expect(first.session.browser.headless)
        #expect(first.session.browser.product.contains("/"))

        let again = try #require(try cli.run("session", "open", "--session", "e2e", "--json").envelope().data)
            .decode(SessionOpenResult.self)
        #expect(!again.created)
        #expect(again.session.browser.pid == first.session.browser.pid)

        let status = try #require(try cli.run("daemon", "status", "--json").envelope().data)
        #expect(status["running"] == true)
        #expect(try #require(status["daemon"]).decode(DaemonStatusResult.self).sessions == [first.session])

        let text = try cli.run("session", "list")
        #expect(text.stdout.hasPrefix("e2e running "))

        #expect(try cli.run("session", "close", "--session", "e2e").status == 0)
        #expect(await CLI.waitUntilGone(pid: Int(first.session.browser.pid), within: .seconds(10)) != nil)
        #expect(!FileManager.default.fileExists(atPath: cli.home + "/sessions/e2e"))

        let missing = try cli.run("session", "close", "--session", "e2e", "--json")
        #expect(missing.status == ExitCode.session.rawValue)
        #expect(try missing.envelope().error?.code == .sessionNotFound)

        #expect(try cli.run("daemon", "stop", "--json").envelope().data == ["stopped": true])
    }

    @Test func stoppingTheDaemonClosesItsBrowsers() async throws {
        let cli = CLI()
        defer { cli.cleanUp() }
        let opened = try #require(try cli.run("session", "open", "--json").envelope().data)
            .decode(SessionOpenResult.self)
        #expect(opened.session.id == .default)
        #expect(try cli.run("daemon", "stop").status == 0)
        #expect(await CLI.waitUntilGone(pid: Int(opened.session.browser.pid), within: .seconds(15)) != nil)
    }

    /// A daemon killed with SIGKILL cannot clean up. The browser must still exit because its pipe closes.
    @Test func killedDaemonLeavesNoBrowserBehind() async throws {
        let cli = CLI()
        defer { cli.cleanUp() }
        let opened = try #require(try cli.run("session", "open", "--json").envelope().data)
            .decode(SessionOpenResult.self)
        let status = try #require(try cli.run("daemon", "status", "--json").envelope().data?["daemon"])
            .decode(DaemonStatusResult.self)

        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/bin/kill")
        kill.arguments = ["-9", String(status.pid)]
        try kill.run()
        kill.waitUntilExit()

        // Measured with Chrome 159: usually under a second, but up to about 30 seconds when the pipe
        // closes within the first seconds after the browser started.
        #expect(await CLI.waitUntilGone(pid: Int(opened.session.browser.pid), within: .seconds(60)) != nil)

        // The next command starts a fresh daemon over the stale socket.
        let reopened = try cli.run("session", "open", "--json")
        #expect(reopened.status == 0, "stderr: \(reopened.stderr)")
        #expect(try #require(try reopened.envelope().data).decode(SessionOpenResult.self).created)
    }
}
