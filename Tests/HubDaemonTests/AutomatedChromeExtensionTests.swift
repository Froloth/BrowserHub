import ABCore
import ABDaemon
import BrowserKit
import Darwin
import Foundation
@testable import HubDaemon
import Testing

@Suite struct AutomatedChromeExtensionTests {
    private static func configuration() throws -> DaemonConfiguration {
        let paths = try AppPaths.resolve(environment: ["BROWSERHUB_HOME": "/nonexistent/hub"], userHome: "/nonexistent")
        return try DaemonConfiguration(paths: paths, buildID: "test", environment: [:])
    }

    /// The `browser` tool path names a retired variable before it starts a daemon that would refuse it silently.
    @Test func retiredVariablesAreNamedBeforeTheDaemonStarts() throws {
        let message = try #require(retiredEnvironmentError(["FROLOTH_BROWSER_CHROME": "/opt/chrome"]))
        #expect(message.hasPrefix("error: FROLOTH_BROWSER_CHROME is no longer read"))
        #expect(message.contains("hint: set BROWSERHUB_AUTOMATED_CHROME instead"))
        #expect(retiredEnvironmentError(["BROWSERHUB_AUTOMATED_CHROME": "/opt/chrome"]) == nil)
        #expect(retiredEnvironmentError(["FROLOTH_BROWSER_NO_EVAL": ""]) == nil)
    }

    /// Only JSON-RPC goes to the engine; BrowserHub's own `hello` and `status` lines stay with BrowserKit.
    @Test func onlyJSONRPCConnectionsAreClaimed() throws {
        let engine = AutomatedChromeExtension(configuration: try Self.configuration())
        #expect(engine.claims(Data(#"{"jsonrpc":"2.0","id":1,"method":"hello","params":{}}"#.utf8)))
        #expect(engine.claims(Data(#"{"id":1,"method":"hello","jsonrpc":"2.0"}"#.utf8)))
        #expect(!engine.claims(Data(#"{"hello":{"agent":"Codex","session":"s#1","project":"","pid":1}}"#.utf8)))
        #expect(!engine.claims(Data(#"{"status":true}"#.utf8)))
        #expect(!engine.claims(Data("not json".utf8)))
    }

    /// The process on the other end comes from the kernel, not from what the client says.
    @Test func thePeerIsReadFromTheSocket() throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { pair.forEach { close($0) } }
        let peer = try #require(AutomatedChromeExtension.peer(of: pair[0]))
        #expect(peer.pid == getpid())
        #expect(peer.startTime == processStartTime(getpid()))
    }

    /// Two agent sessions in one queue: the second waits, then fails with `busy` while the first holds the
    /// browser session, and gets its turn once the first gives it back.
    @Test func aSecondSessionWaitsThenFailsWithBusy() async throws {
        let queue = QueueCoordination()
        // Through the protocol, as the daemon calls it.
        let turns: any WriteTurns = QueueTurns(queue)
        let resource = AutomatedChrome.resource(session: "default")
        func holder(_ session: String) -> TurnHolder {
            TurnHolder(
                agent: "Codex", session: session, project: "p", pid: getpid(), processStart: processStartTime(getpid()))
        }
        try await turns.take(resource, by: holder("first"), purpose: "page.click", seconds: 1)
        #expect(queue.snapshot().holders[resource]?.session == "first")
        do {
            try await turns.take(resource, by: holder("second"), purpose: "page.click", seconds: 0.2)
            Issue.record("the second session got the turn while the first held it")
        } catch {
            #expect(error.code == .busy && error.retryable)
            #expect(error.message.contains("automated_chrome/default"))
        }
        await turns.give(resource, by: "first")
        try await turns.take(resource, by: holder("second"), purpose: "page.click", seconds: 1)
        await turns.giveAll(by: "second")
        #expect(queue.snapshot().holders.isEmpty)
    }
}
