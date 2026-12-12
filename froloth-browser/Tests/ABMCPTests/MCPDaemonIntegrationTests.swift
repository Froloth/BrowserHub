import ABClient
import ABCore
import ABDaemon
import ABMCP
import ABProtocol
import ABSystem
import Foundation
import NIOPosix
import Testing

private final class BundleToken {}

/// A daemon running in this test process on a throwaway home. Its sessions start `ab-fake-browser`,
/// which answers on the DevTools pipe like a browser and needs no desktop session.
struct InProcessDaemon {
    static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    let home: String
    let client: DaemonClient
    let shutdown: ShutdownRequest
    let task: Task<Int32, Never>

    static var productsDirectory: URL {
        #if os(macOS)
        Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        #else
        Bundle.main.bundleURL
        #endif
    }

    static func start() async throws -> Self {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("abmcp-\(UUID().uuidString.prefix(8))")
        let fakeBrowser = productsDirectory.appendingPathComponent("ab-fake-browser").path
        try #require(FileManager.default.isExecutableFile(atPath: fakeBrowser), "build ab-fake-browser first")
        let environment = ["FROLOTH_BROWSER_HOME": directory.path, "FROLOTH_BROWSER_CHROME": fakeBrowser]
        let paths = try AppPaths.resolve(environment: environment, userHome: directory.path)
        // The client compares the daemon's build with this binary's; the in-process daemon claims the same one.
        let daemonExecutable = productsDirectory.appendingPathComponent("froloth-browserd").path
        let configuration = try DaemonConfiguration(
            paths: paths, buildID: BuildIdentity.ofExecutable(atPath: daemonExecutable), environment: environment)
        let request = ShutdownRequest()
        let running = Task { await Daemon.run(configuration: configuration, shutdown: request) }
        let daemonClient = DaemonClient(
            configuration: DaemonClientConfiguration(
                paths: paths, daemonExecutable: daemonExecutable, environment: environment),
            group: group)
        let daemon = Self(home: directory.path, client: daemonClient, shutdown: request, task: running)
        try await daemon.waitUntilListening()
        return daemon
    }

    private func waitUntilListening() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            let hello = try? await client.withConnection(autoStart: false) { connection in
                connection.hello
            }
            if hello != nil { return }
            try await clock.sleep(for: .milliseconds(20))
        }
        await stop()
        Issue.record("the in-process daemon did not start listening")
        throw ABError(.daemonUnreachable, "the in-process daemon did not start")
    }

    func stop() async {
        shutdown.trigger()
        _ = await task.value
        try? FileManager.default.removeItem(atPath: home)
    }
}

/// MCP tools against a real daemon: the whole path from `tools/call` to the daemon and back.
@Suite(.serialized) struct MCPDaemonIntegrationTests {
    private static func call(
        _ server: MCPServer, _ tool: String, _ arguments: JSONValue = [:]
    ) async throws -> (JSONValue, Bool) {
        let request = try MCPServerTests.request(1, "tools/call", ["name": .string(tool), "arguments": arguments])
        return try MCPServerTests.toolOutput(try await MCPServerTests.ask(server, request))
    }

    @Test func toolsOpenListAndCloseASessionThenStopTheDaemon() async throws {
        let daemon = try await InProcessDaemon.start()
        do {
            try await Self.exercise(MCPServer(backend: DaemonBackend(client: daemon.client), info: .init(version: "t")))
            await daemon.stop()
        } catch {
            await daemon.stop()
            throw error
        }
    }

    private static func exercise(_ server: MCPServer) async throws {
        let (status, statusFailed) = try await call(server, "daemon_status")
        #expect(!statusFailed)
        #expect(status["running"] == true)
        #expect(status["daemon"]?["sessions"]?.arrayValue?.isEmpty == true)

        let (opened, openFailed) = try await call(server, "session_open", ["session": "mcp1"])
        #expect(!openFailed)
        #expect(opened["created"] == true)
        #expect(opened["session"]?["state"] == "running")
        #expect(opened["session"]?["browser"]?["product"] == "FakeBrowser/1.0")

        let (listed, _) = try await call(server, "session_list")
        #expect(listed["sessions"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["mcp1"])

        let (invalid, invalidFailed) = try await call(server, "page_open", ["session": "mcp1"])
        #expect(invalidFailed)
        #expect(invalid["code"] == "invalid_arguments")

        let (missing, missingFailed) = try await call(server, "session_close", ["session": "nope"])
        #expect(missingFailed)
        #expect(missing["code"] == "session_not_found")

        let (closed, closeFailed) = try await call(server, "session_close", ["session": "mcp1"])
        #expect(!closeFailed)
        #expect(closed["ok"] == true)

        let (stopped, _) = try await call(server, "daemon_stop")
        #expect(stopped == ["stopped": true])
        // Without a daemon the read-only tools answer without starting one.
        let (after, _) = try await call(server, "daemon_status")
        #expect(after == ["running": false])
        let (none, _) = try await call(server, "session_list")
        #expect(none == ["sessions": []])
    }
}
