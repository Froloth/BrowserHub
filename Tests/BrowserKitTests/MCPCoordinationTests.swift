import Foundation
import Testing
@testable import BrowserKit

/// The `browser` tool of mac-pilot main (mac-cu 3.0.0) main.swift: mac-cu 2.3.0 without `verify`.
private let macCUActions = ["tabs", "open", "navigate", "select_tab", "close_tab", "back", "forward", "reload", "page", "click", "fill",
                            "key", "wait", "js", "screenshot", "network", "response_body", "console", "cookies", "quit"]
private let macCUProperties: Set = ["action", "engine", "url", "text", "browser", "tab", "element", "key", "code", "selector", "seconds",
                                    "text_limit", "filter", "limit", "request_id", "read", "tree", "wait"]
/// What BrowserHub adds to it (owner decision, BH-7.4): one engine and the session of that engine; the agent browser
/// plan (AB-04) adds the independent `backend` and the `ref` of a page read. The 20 actions stay.
private let addedProperties: Set = ["session", "backend", "ref"]
private let engines = ["apple_events", "extension", "devtools", "automated_chrome"]

private func identity(_ name: String, pid: Int32 = getpid()) -> SessionIdentity {
    SessionIdentity(agent: "Agent \(name)", session: name, project: "", pid: pid, processStart: processStartTime(pid))
}

@Suite struct ToolSchema {
    @Test func toolsListHasTheMacCUBrowserToolWithoutVerifyPlusAutomatedChrome() throws {
        let reply = try #require(mcpReply(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], version: "t") { _ in [:] })
        let tools = try #require((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.map { $0["name"] as? String } == ["browser"])
        let schema = try #require(tools[0]["inputSchema"] as? [String: Any])
        let props = try #require(schema["properties"] as? [String: [String: Any]])
        #expect(Set(props.keys) == macCUProperties.union(addedProperties))
        #expect(props["action"]?["enum"] as? [String] == macCUActions)
        #expect(props["engine"]?["enum"] as? [String] == engines)
        #expect(props["backend"]?["enum"] as? [String] == ["chromium", "webkit"])
        let description = try #require(tools[0]["description"] as? String)
        #expect(description.contains("navigator.webdriver and HeadlessChrome"), "the automated engine says sites can detect it")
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

    @Test func initializeInstructionsFollowTheLauncherDefault() throws {
        func instructions(_ choice: String?) throws -> String {
            let environment = choice.map { ["BROWSERHUB_DEFAULT_BACKEND": $0] } ?? [:]
            let reply = try #require(mcpReply(["jsonrpc": "2.0", "id": 1, "method": "initialize"], version: "t", environment: environment) { _ in [:] })
            return try #require((reply["result"] as? [String: Any])?["instructions"] as? String)
        }
        #expect(try instructions(nil) == serverInstructions, "without a launcher the legacy text stays")
        #expect(try instructions("bogus") == serverInstructions)
        #expect(serverInstructions.contains("apple_events (user's Chrome/Safari; default)"))
        #expect(try instructions("chromium").contains("Default backend chromium"))
        #expect(try instructions("webkit").contains("Default backend webkit"))
        #expect(try instructions("required").contains("calls without one are refused"))
        for choice in ["chromium", "webkit", "required"] {
            let text = try instructions(choice)
            #expect(text.count <= 400 && !text.contains("; default)"), "\(choice)")
            #expect(text.hasSuffix("Hand CAPTCHAs and human checks to the user."))
        }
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
        let home = BrowserHome(folder: URL(fileURLWithPath: "/nonexistent"))
        let tool = BrowserTool(devTools: DevToolsEngines(home: home), extensions: ExtensionEngines(home: home))
        return BrowserSession(identity: identity("me"), tool: tool, coordination: coordination)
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

/// An engine a daemon extension adds, answering every call with a fixed result.
private final class FakeHostedEngine: HostedEngine {
    var calls: [String] = [], gate: BrowserError?
    func resource(_ args: [String: Any]) -> String { "browser:hosted/" + (args["session"] as? String ?? "default") }
    func engine(action: String, args: [String: Any]) throws -> BrowserEngine { calls.append("engine \(action)"); return FakePageEngine() }
    func finished(action: String, args: [String: Any]) throws {
        calls.append("finished \(action)")
        if let gate { throw gate }
    }
    func label(_ args: [String: Any]) -> String? { "hosted label" }
    func quitText(_ args: [String: Any]) -> String { "Closed the hosted session." }
}

private final class FakePageEngine: BrowserEngine {
    var appName: String { "Fake" }
    var pid: pid_t? { nil }
    func evaluate(_ expression: String) throws -> Any? { nil }
    func tabs() throws -> String { "Tabs: t1" }
    func nav(_ action: String, _ argument: String) throws {}
    func click(_ element: Int) throws -> String { "Clicked \(element)." }
    func fill(_ element: Int, _ text: String) throws -> String { "Filled \(element)." }
    func press(_ combination: String) throws -> String { "Pressed." }
    func screenshot() throws -> String? { nil }
    func network(filter: String?, limit: Int) throws -> String { "" }
    func responseBody(_ requestID: String) throws -> String { "" }
    func console(limit: Int) throws -> String { "" }
    func cookies() throws -> String { "" }
    func quit() throws {}
    func pageData(textLimit: Int) throws -> [String: Any] { [:] }
}

@Suite struct HostedEngines {
    private func session(_ coordination: FakeCoordination, _ engine: FakeHostedEngine) -> BrowserSession {
        BrowserSession(identity: identity("me"), tool: BrowserTool(devTools: DevToolsEngines(home: BrowserHome(folder: URL(fileURLWithPath: "/nonexistent"))),
                                                                   hosted: ["hosted": engine]),
                       coordination: coordination)
    }

    private func text(_ result: [String: Any]) -> String? { (result["content"] as? [[String: Any]])?.first?["text"] as? String }

    @Test func aWriteTakesTheResourceTheEngineNamesAndTheResultCarriesItsLabel() throws {
        let (c, engine) = (FakeCoordination(), FakeHostedEngine())
        let result = session(c, engine).call(["action": "click", "engine": "hosted", "session": "work", "element": 3])
        #expect(c.calls == ["acquire browser:hosted/work click 15.0", "waiting", "release browser:hosted/work"])
        #expect(engine.calls == ["engine click", "finished click"])
        #expect(text(result) == "hosted label\nClicked 3.")
    }

    @Test func aGateAfterTheActionIsAPartialResultThatKeepsWhatHappened() throws {
        let (c, engine) = (FakeCoordination(), FakeHostedEngine())
        engine.gate = BrowserError(.refused, "A person must solve the check on this page.")
        let result = session(c, engine).call(["action": "click", "engine": "hosted", "element": 3])
        #expect(result["isError"] as? Bool == true)
        let info = try #require(result["structuredContent"] as? [String: Any])
        #expect(info["effect"] as? String == "partial")
        #expect(info["sent"] as? [String] == ["click"])
        #expect(text(result) == "Clicked 3.\n\nA person must solve the check on this page.")
    }

    @Test func quitUsesTheEnginesText() {
        let result = session(FakeCoordination(), FakeHostedEngine()).call(["action": "quit", "engine": "hosted"])
        #expect(text(result) == "hosted label\nClosed the hosted session.")
    }

    @Test func automatedChromeOutsideTheDaemonIsRefusedClearly() {
        let tool = BrowserTool(devTools: DevToolsEngines(home: BrowserHome(folder: URL(fileURLWithPath: "/nonexistent"))))
        #expect(throws: BrowserError.self) { try tool.call(["action": "tabs", "engine": "automated_chrome"]) }
    }
}
