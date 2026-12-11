import Foundation
import Testing
@testable import BrowserKit

/// The `browser` tool of mac-pilot main (mac-cu 3.0.0) main.swift: mac-cu 2.3.0 without `verify`.
private let macCUActions = ["tabs", "open", "navigate", "select_tab", "close_tab", "back", "forward", "reload", "page", "click", "fill",
                            "key", "wait", "js", "screenshot", "network", "response_body", "console", "cookies", "quit"]
private let macCUProperties: Set = ["action", "engine", "url", "text", "browser", "tab", "element", "key", "code", "selector", "seconds",
                                    "text_limit", "filter", "limit", "request_id", "read", "tree", "wait"]

private func identity(_ name: String, pid: Int32 = getpid()) -> SessionIdentity {
    SessionIdentity(agent: "Agent \(name)", session: name, project: "", pid: pid, processStart: processStartTime(pid))
}

@Suite struct ToolSchema {
    @Test func toolsListHasTheMacCUBrowserToolWithoutVerify() throws {
        let reply = try #require(mcpReply(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], version: "t") { _ in [:] })
        let tools = try #require((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.map { $0["name"] as? String } == ["browser"])
        let schema = try #require(tools[0]["inputSchema"] as? [String: Any])
        let props = try #require(schema["properties"] as? [String: [String: Any]])
        #expect(Set(props.keys) == macCUProperties)
        #expect(props["action"]?["enum"] as? [String] == macCUActions)
        #expect(props["engine"]?["enum"] as? [String] == ["apple_events", "extension", "devtools"])
        #expect(schema["required"] as? [String] == ["action"])
    }

    @Test func initializeHasShortInstructionsAndUnknownToolsAreErrors() throws {
        let initialize = try #require(mcpReply(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]], version: "t") { _ in [:] })
        let instructions = try #require((initialize["result"] as? [String: Any])?["instructions"] as? String)
        #expect(!instructions.isEmpty && instructions.count <= 400)
        let call = try #require(mcpReply(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "act"]], version: "t") { _ in [:] })
        #expect((call["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(mcpReply(["jsonrpc": "2.0", "method": "notifications/initialized"], version: "t") { _ in [:] } == nil)
    }
}

@Suite struct Queue {
    @Test func waitersGetTheEngineInArrivalOrderAndAreNamedToTheHolder() throws {
        let queue = QueueCoordination(), order = NSLock()
        var acquired: [String] = []
        _ = try queue.acquire("browser:devtools", by: identity("x"), purpose: "click", seconds: 1)
        let group = DispatchGroup()
        for (i, name) in ["b", "c"].enumerated() {
            group.enter()
            Thread.detachNewThread {
                usleep(useconds_t(50_000 * (i + 1)))
                _ = try? queue.acquire("browser:devtools", by: identity(name), purpose: "click", seconds: 5)
                order.withLock { acquired.append(name) }
                usleep(50_000)
                queue.release("browser:devtools", by: name)
                group.leave()
            }
        }
        usleep(300_000)
        #expect(queue.waiting(behind: "x").map { "\($0.waiter.session)#\($0.position)" } == ["b#1", "c#2"])
        queue.release("browser:devtools", by: "x")
        group.wait()
        #expect(acquired == ["b", "c"])
    }

    @Test func aWaitThatRunsOutIsBusyAndLeavesTheQueue() throws {
        let queue = QueueCoordination()
        _ = try queue.acquire("browser:devtools", by: identity("x"), purpose: "click", seconds: 0)
        do { _ = try queue.acquire("browser:devtools", by: identity("y"), purpose: "fill", seconds: 0.2); Issue.record("expected busy") }
        catch let error as BrowserError {
            #expect(error.kind == .busy)
            #expect(error.message.contains("Agent x"))
        }
        #expect(queue.waiting(behind: "x").isEmpty)
    }

    @Test func aHolderWhoseProcessDiedIsReplacedWithoutWaitingForItsTimeout() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep"); child.arguments = ["30"]
        try child.run()
        let queue = QueueCoordination()
        _ = try queue.acquire("browser:devtools", by: identity("gone", pid: child.processIdentifier), purpose: "click", seconds: 0)
        child.terminate(); child.waitUntilExit()
        let waited = try queue.acquire("browser:devtools", by: identity("next"), purpose: "click", seconds: 5)
        #expect(waited < 1)
    }

    @Test func releaseAllFreesAClosedConnection() throws {
        let queue = QueueCoordination()
        _ = try queue.acquire("browser:devtools", by: identity("x"), purpose: "click", seconds: 0)
        queue.releaseAll("x")
        #expect(queue.snapshot().holders.isEmpty)
    }
}

/// Coordination whose state the test sets, recording what the session asks of it.
private final class FakeCoordination: BrowserCoordination {
    var calls: [String] = [], waiters: [CoordinationWait] = []
    func acquire(_ resource: String, by holder: SessionIdentity, purpose: String, seconds: Double) throws -> Double {
        calls.append("acquire \(resource) \(purpose) \(seconds)"); return 1.234
    }
    func release(_ resource: String, by session: String) { calls.append("release \(resource)") }
    func waiting(behind session: String) -> [CoordinationWait] { calls.append("waiting"); return waiters }
}

@Suite struct SessionResults {
    private func session(_ coordination: FakeCoordination) -> BrowserSession {
        BrowserSession(identity: identity("me"), tool: BrowserTool(devTools: DevToolsEngines(home: BrowserHome(folder: URL(fileURLWithPath: "/nonexistent")))),
                       coordination: coordination)
    }

    @Test func readActionsDoNotWait() {
        let c = FakeCoordination()
        _ = session(c).call(["action": "page", "engine": "extension"])
        #expect(!c.calls.contains { $0.hasPrefix("acquire") })
    }

    @Test func writeActionsHoldTheEngineAndTellTheHolderWhoWaits() throws {
        let c = FakeCoordination()
        c.waiters = [CoordinationWait(resource: "browser:extension", waiter: identity("other"), position: 1)]
        let result = session(c).call(["action": "click", "engine": "extension", "element": 1, "wait": 500])
        #expect(c.calls == ["acquire browser:extension click 120.0", "waiting", "release browser:extension"])
        let info = try #require(result["structuredContent"] as? [String: Any])
        let coordination = try #require(info["coordination"] as? [String: Any])
        #expect((coordination["waiting"] as? [[String: Any]])?.first?["session"] as? String == "other")
        #expect(coordination["waited_seconds"] as? Double == 1.23)
        let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(text.hasSuffix("Coordination: Agent other waiting for Browser engine extension."))
        #expect(info["kind"] as? String == "unsupported", "the extension engine is refused with a clear message")
    }

    @Test func verifyIsRefused() {
        let result = session(FakeCoordination()).call(["action": "click", "engine": "devtools", "element": 1, "verify": [:]])
        #expect(result["isError"] as? Bool == true)
        #expect((result["structuredContent"] as? [String: Any])?["kind"] as? String == "unsupported")
    }
}
