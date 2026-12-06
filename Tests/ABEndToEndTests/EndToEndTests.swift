import ABCore
import ABProtocol
import Dispatch
import Foundation
import Testing

private final class BundleToken {}
private final class DataBox: @unchecked Sendable {
    var data = Data()
}

/// Runs the built `agent-browser` binary against a private home directory.
struct CLI: Sendable {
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

    init(browser: TestBrowser? = nil) {
        extraEnvironment = browser?.environment ?? [:]
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-e2e-\(UUID().uuidString.prefix(8))").path
    }

    func run(_ arguments: String...) throws -> Result {
        try run(arguments)
    }

    func run(_ arguments: [String]) throws -> Result {
        let process = Process()
        process.executableURL = Self.productsDirectory.appendingPathComponent("agent-browser")
        process.arguments = arguments
        process.environment = buildEnvironment()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exited.signal()
        }
        try process.run()
        let outputBox = DataBox()
        let errorBox = DataBox()
        let ioGroup = DispatchGroup()
        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outputBox.data = stdout.fileHandleForReading.readDataToEndOfFile()
            ioGroup.leave()
        }
        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errorBox.data = stderr.fileHandleForReading.readDataToEndOfFile()
            ioGroup.leave()
        }
        if exited.wait(timeout: .now() + .seconds(60)) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + .seconds(5))
            ioGroup.wait()
            throw ABError(.timeout, "agent-browser \(arguments.joined(separator: " ")) timed out")
        }
        ioGroup.wait()
        return Result(
            status: process.terminationStatus,
            stdout: String(decoding: outputBox.data, as: UTF8.self),
            stderr: String(decoding: errorBox.data, as: UTF8.self))
    }

    func runAsync(_ arguments: [String]) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Swift.Result { try self.run(arguments) })
            }
        }
    }

    private func buildEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["AGENT_BROWSER_HOME"] = home
        environment["AGENT_BROWSER_SOCKET"] = nil
        environment["AGENT_BROWSER_SESSION"] = nil
        environment["AGENT_BROWSER_DAEMON_IDLE_SECONDS"] = nil
        environment.merge(extraEnvironment) { _, extra in extra }
        return environment
    }

    /// Stops the daemon and removes the home directory.
    func cleanUp() {
        _ = try? run("daemon", "stop")
        try? FileManager.default.removeItem(atPath: home)
    }

    static func isAlive(pid: Int) -> Bool {
        signal("-0", pid: pid)
    }

    /// Runs `/bin/kill`. Returns true when the signal was delivered.
    @discardableResult
    static func signal(_ signal: String, pid: Int) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/kill")
        process.arguments = [signal, String(pid)]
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

/// The browser a test drives. The stand-in is always there; a real browser only when one is installed.
enum TestBrowser: String, CaseIterable, CustomTestStringConvertible {
    /// `ab-fake-browser`: answers on the DevTools pipe like a browser and needs no desktop session.
    case fake
    case real

    static var available: [TestBrowser] {
        CLI.isBrowserAvailable ? [.fake, .real] : [.fake]
    }

    var testDescription: String { rawValue }

    var environment: [String: String] {
        switch self {
        case .fake: ["AGENT_BROWSER_CHROME": CLI.productsDirectory.appendingPathComponent("ab-fake-browser").path]
        case .real: [:]
        }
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

    @Test func invalidProfileNameIsAUsageErrorAndStartsNothing() throws {
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        let result = try cli.run("session", "open", "--profile", "../escape", "--json")
        #expect(result.status == ExitCode.usage.rawValue)
        #expect(try result.envelope().error?.message == "invalid profile name")
        #expect(try cli.run("daemon", "status", "--json").envelope().data == ["running": false])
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

@Suite(.serialized)
struct EndToEndTests {
    @Test(arguments: TestBrowser.available)
    func sessionLifecycleThroughTheCLI(browser: TestBrowser) async throws {
        let cli = CLI(browser: browser)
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

    @Test(arguments: TestBrowser.available)
    func stoppingTheDaemonClosesItsBrowsers(browser: TestBrowser) async throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        let opened = try #require(try cli.run("session", "open", "--json").envelope().data)
            .decode(SessionOpenResult.self)
        #expect(opened.session.id == .default)
        #expect(try cli.run("daemon", "stop").status == 0)
        #expect(await CLI.waitUntilGone(pid: Int(opened.session.browser.pid), within: .seconds(15)) != nil)
    }

    /// A daemon killed with SIGKILL cannot clean up. The browser must still exit because its pipe closes.
    @Test(arguments: TestBrowser.available)
    func killedDaemonLeavesNoBrowserBehind(browser: TestBrowser) async throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        let opened = try #require(try cli.run("session", "open", "--json").envelope().data)
            .decode(SessionOpenResult.self)
        let status = try #require(try cli.run("daemon", "status", "--json").envelope().data?["daemon"])
            .decode(DaemonStatusResult.self)

        #expect(CLI.signal("-9", pid: Int(status.pid)))

        // Measured with Chrome 159: usually under a second, but up to about 30 seconds when the pipe
        // closes within the first seconds after the browser started.
        #expect(await CLI.waitUntilGone(pid: Int(opened.session.browser.pid), within: .seconds(60)) != nil)

        // The next command starts a fresh daemon over the stale socket.
        let reopened = try cli.run("session", "open", "--json")
        #expect(reopened.status == 0, "stderr: \(reopened.stderr)")
        #expect(try #require(try reopened.envelope().data).decode(SessionOpenResult.self).created)
    }
}

/// Profiles, idle sessions and leftovers. These need no real browser: the stand-in is enough.
@Suite(.serialized)
struct SessionManagementTests {
    private static func open(_ cli: CLI, _ arguments: String...) throws -> CLI.Result {
        // `run` is variadic, so the fixed arguments are spelled out per case.
        switch arguments.count {
        case 0: try cli.run("session", "open", "--json")
        case 2: try cli.run("session", "open", "--json", arguments[0], arguments[1])
        default: try cli.run("session", "open", "--json", arguments[0], arguments[1], arguments[2], arguments[3])
        }
    }

    private static func session(_ result: CLI.Result) throws -> SessionOpenResult {
        try #require(try result.envelope().data, "stderr: \(result.stderr)").decode(SessionOpenResult.self)
    }

    @Test func aNamedProfileOutlivesItsSession() async throws {
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        let opened = try Self.session(try Self.open(cli, "--profile", "work"))
        #expect(opened.created)
        #expect(opened.session.profile?.rawValue == "work")
        #expect(FileManager.default.fileExists(atPath: cli.home + "/profiles/work"))
        #expect(FileManager.default.fileExists(atPath: cli.home + "/sessions/default/browser.json"))
        #expect(!FileManager.default.fileExists(atPath: cli.home + "/sessions/default/profile"))
        #expect(try cli.run("session", "list").stdout.hasSuffix("headless profile work\n"))

        #expect(try cli.run("session", "close").status == 0)
        #expect(await CLI.waitUntilGone(pid: Int(opened.session.browser.pid), within: .seconds(10)) != nil)
        #expect(!FileManager.default.fileExists(atPath: cli.home + "/sessions/default"))
        #expect(FileManager.default.fileExists(atPath: cli.home + "/profiles/work"))

        // A session without a profile keeps its profile inside the session directory.
        let temporary = try Self.session(try Self.open(cli))
        #expect(temporary.session.profile == nil)
        #expect(FileManager.default.fileExists(atPath: cli.home + "/sessions/default/profile"))
    }

    @Test func aProfileIsUsedByOneSessionAtATime() throws {
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        let first = try Self.session(try Self.open(cli, "--session", "a", "--profile", "work"))

        let second = try Self.open(cli, "--session", "b", "--profile", "work")
        #expect(second.status == ExitCode.session.rawValue)
        let inUse = try #require(try second.envelope().error)
        #expect(inUse.code == .profileInUse)
        #expect(inUse.details == ["profile": "work", "session": "a"])

        // The session exists with another profile: say so instead of silently reusing it.
        let other = try Self.open(cli, "--session", "a", "--profile", "play")
        #expect(other.status == ExitCode.usage.rawValue)
        #expect(try other.envelope().error?.message == "session a is open with profile work")

        // Without a profile the open means "this session, as it is".
        let reused = try Self.session(try Self.open(cli, "--session", "a"))
        #expect(!reused.created)
        #expect(reused.session == first.session)

        // Once the first session is closed the profile is free.
        #expect(try cli.run("session", "close", "--session", "a").status == 0)
        #expect(try Self.session(try Self.open(cli, "--session", "b", "--profile", "work")).created)
        #expect(try cli.run("session", "list", "--json").envelope().data?["sessions"]?.arrayValue?.count == 1)
    }

    @Test func aSessionNobodyUsesIsClosed() async throws {
        var cli = CLI(browser: .fake)
        cli.extraEnvironment["AGENT_BROWSER_SESSION_IDLE_SECONDS"] = "1"
        defer { cli.cleanUp() }
        let opened = try Self.session(try Self.open(cli))
        #expect(await CLI.waitUntilGone(pid: Int(opened.session.browser.pid), within: .seconds(10)) != nil)
        let status = try #require(try cli.run("daemon", "status", "--json").envelope().data)
        // The daemon itself stays: it has its own, longer idle time.
        #expect(status["running"] == true)
        #expect(status["daemon"]?["sessions"] == [])
        #expect(!FileManager.default.fileExists(atPath: cli.home + "/sessions/default"))
    }

    /// A browser that hangs keeps running after its daemon was killed. The next daemon must kill it
    /// before it opens a session, or the profile would be used by two browsers.
    @Test func theNextDaemonKillsABrowserThatOutlivedItsDaemon() async throws {
        var cli = CLI(browser: .fake)
        cli.extraEnvironment["AB_FAKE_BROWSER_LINGER"] = "1"
        defer { cli.cleanUp() }
        let first = try Self.session(try Self.open(cli, "--profile", "work"))
        let leftover = Int(first.session.browser.pid)
        defer { CLI.signal("-9", pid: leftover) }
        let daemon = try #require(try cli.run("daemon", "status", "--json").envelope().data?["daemon"])
            .decode(DaemonStatusResult.self)

        #expect(CLI.signal("-9", pid: Int(daemon.pid)))
        #expect(await CLI.waitUntilGone(pid: Int(daemon.pid), within: .seconds(5)) != nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(CLI.isAlive(pid: leftover), "the stand-in was meant to outlive its daemon")

        let second = try Self.session(try Self.open(cli, "--profile", "work"))
        #expect(second.created)
        #expect(second.session.browser.pid != first.session.browser.pid)
        #expect(!CLI.isAlive(pid: leftover))
        #expect(try String(contentsOfFile: cli.home + "/logs/daemon.log", encoding: .utf8)
            .contains("killed the leftover browser of session default, pid \(leftover)"))
    }
}
