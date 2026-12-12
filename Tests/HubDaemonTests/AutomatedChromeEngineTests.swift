import ABChromium
import ABCore
import ABProtocol
import BrowserKit
import Foundation
import Synchronization
import Testing

@testable import HubDaemon

/// A daemon that records what the engine asks and answers CDP commands like a page with one frame.
private final class FakeBackend: AutomatedChromeBackend {
    let calls = Mutex<[String]>([])
    let evaluated = Mutex<[JSONValue]>([])
    let refusal = Mutex<ABError?>(nil)
    let tabs: JSONValue

    init(tabs: JSONValue = .object(["tabs": .array([])])) {
        self.tabs = tabs
    }

    private func record(_ call: String) {
        calls.withLock { $0.append(call) }
    }

    func command(_ method: RPCMethod, _ params: [String: JSONValue]) async throws(ABError) -> JSONValue {
        let keys = params.keys.sorted().map { "\($0)=\(params[$0]?.stringValue ?? "")" }.joined(separator: " ")
        record("\(method.rawValue) \(keys)")
        return method == .tabList ? tabs : .object([:])
    }

    func openIfNeeded(session: SessionID) async throws(ABError) {
        record("open \(session.rawValue)")
    }

    func admitPageWrite(session: SessionID) async throws(ABError) {
        record("admit \(session.rawValue)")
        if let refusal = refusal.withLock({ $0 }) { throw refusal }
    }

    func pauseAtGate(session: SessionID) async throws(ABError) {
        record("gate \(session.rawValue)")
    }

    func pageCommand(
        session: SessionID, checkingLease: Bool, method: String, params: JSONValue
    ) async throws(ABError) -> JSONValue {
        try BrowserPage.validateHostedEngineCommand(method, params: params)
        record("cdp \(method)\(checkingLease ? " leased" : "")")
        switch method {
        case "Page.getFrameTree":
            return .object(["frameTree": .object(["frame": .object(["id": .string("F1")])])])
        case "Page.createIsolatedWorld":
            return .object(["executionContextId": .number(7)])
        case "Runtime.evaluate":
            evaluated.withLock { $0.append(params) }
            let expression = params["expression"]?.stringValue ?? ""
            let value: JSONValue = expression.contains("__bhWorld = ") ? .number(0) : .number(42)
            return .object(["result": .object(["value": value])])
        default:
            return .object([:])
        }
    }

    func networkRecords(session: SessionID) async throws(ABError) -> [NetworkRecord] {
        var record = NetworkRecord(requestId: "r1", url: "https://example.com/", method: "GET", timestampMs: 0)
        record.status = 200
        record.resourceType = "Document"
        return [record]
    }
}

@Suite struct AutomatedChromeEngineTests {
    private func tool(_ backend: FakeBackend) -> (BrowserTool, AutomatedChromeEngine) {
        let engine = AutomatedChromeEngine(backend: backend)
        let home = BrowserHome(folder: URL(fileURLWithPath: "/nonexistent"))
        return (BrowserTool(devTools: DevToolsEngines(home: home), hosted: ["automated_chrome": engine]), engine)
    }

    @Test func eachSessionIsItsOwnQueueResource() {
        let engine = AutomatedChromeEngine()
        #expect(engine.resource([:]) == "browser:automated_chrome/default")
        #expect(engine.resource(["session": "work"]) == "browser:automated_chrome/work")
    }

    @Test func jsOpensTheSessionAndRunsOnlyInBrowserHubsIsolatedWorld() throws {
        let backend = FakeBackend()
        let (tool, _) = tool(backend)
        let result = try tool.call(["action": "js", "engine": "automated_chrome", "session": "work", "code": "6 * 7"])
        #expect(result.text.hasPrefix("automated_chrome session \"work\" (sites can tell it is automated"))
        #expect(result.text.hasSuffix("\n42"))
        let calls = backend.calls.withLock { $0 }
        #expect(calls.first == "open work")
        #expect(!calls.contains { $0.hasPrefix("admit") || $0.hasPrefix("gate") }, "a script read is not a page write")
        let contexts = backend.evaluated.withLock { $0 }.map { $0["contextId"]?.intValue }
        #expect(!contexts.isEmpty && contexts.allSatisfy { $0 == 7 })
    }

    @Test func theIsolatedWorldIsKeptBetweenCallsAndDroppedAfterNavigation() throws {
        let backend = FakeBackend()
        let (tool, engine) = tool(backend)
        _ = try tool.call(["action": "js", "engine": "automated_chrome", "code": "1"])
        _ = try tool.call(["action": "js", "engine": "automated_chrome", "code": "2"])
        let made = backend.calls.withLock { $0 }.filter { $0 == "cdp Page.createIsolatedWorld" }
        #expect(made.count == 1)
        let transport = AutomatedChromeTransport(owner: engine, backend: backend, session: .default, writes: false)
        #expect(transport.world != nil)
        try transport.nav("navigate", "https://example.com/")
        #expect(transport.world == nil)
    }

    @Test func navigationAndTabsRunAsRouterCommandsOfTheSession() throws {
        let tabs: JSONValue = .object(["tabs": .array([
            .object(["id": .string("t1"), "url": .string("https://a.test/"), "title": .string("A"), "active": .bool(false)]),
            .object(["id": .string("t2"), "url": .string("https://b.test/"), "title": .string("B"), "active": .bool(true)])
        ])])
        let backend = FakeBackend(tabs: tabs)
        let transport = AutomatedChromeTransport(
            owner: AutomatedChromeEngine(), backend: backend, session: try SessionID("work"), writes: false)
        for (action, argument) in [
            ("open", "https://n.test/"), ("navigate", "https://m.test/"), ("select_tab", "t2"), ("close_tab", "t1"),
            ("back", ""), ("forward", ""), ("reload", "")
        ] {
            try transport.nav(action, argument)
        }
        try transport.quit()
        #expect(backend.calls.withLock { $0 } == [
            "tab.new session=work url=https://n.test/", "page.open session=work url=https://m.test/",
            "tab.switch session=work tab=t2", "tab.close session=work tab=t1", "page.back session=work",
            "page.forward session=work", "page.reload session=work", "session.close session=work"
        ])
        #expect(try transport.tabs() == "Tabs (id, * = the tab BrowserHub works on):\nt1 A — https://a.test/\nt2 * B — https://b.test/")
    }

    @Test func pageWritesAreAdmittedCheckedAgainInTheQueueAndCheckedForAGate() throws {
        let backend = FakeBackend()
        let engine = AutomatedChromeEngine(backend: backend)
        let page = try engine.engine(action: "key", args: ["session": "work"])
        _ = try page.press("Enter")
        try engine.finished(action: "key", args: ["session": "work"])
        let calls = backend.calls.withLock { $0 }
        #expect(Array(calls.prefix(2)) == ["open work", "admit work"])
        #expect(calls.contains("cdp Input.dispatchKeyEvent leased"))
        #expect(calls.last == "gate work")
    }

    @Test func aPersonInControlRefusesAWriteBeforeAnyInput() {
        let backend = FakeBackend()
        backend.refusal.withLock { $0 = ABError(.humanRequired, "a person controls session work", hint: "wait for handback") }
        let engine = AutomatedChromeEngine(backend: backend)
        #expect {
            _ = try engine.engine(action: "click", args: ["session": "work"])
        } throws: { error in
            guard let error = error as? BrowserError else { return false }
            return error.kind == .refused && error.message.contains("[human_required]")
                && error.message.contains("hint: wait for handback")
        }
        #expect(!backend.calls.withLock { $0 }.contains { $0.hasPrefix("cdp Input") })
    }

    @Test func quitDoesNotOpenASessionFirst() throws {
        let backend = FakeBackend()
        let (tool, _) = tool(backend)
        let result = try tool.call(["action": "quit", "engine": "automated_chrome", "session": "work"])
        #expect(result.text.hasSuffix("Closed automated_chrome session \"work\"."))
        #expect(backend.calls.withLock { $0 } == ["session.close session=work"])
    }

    @Test func anInvalidSessionNameIsAnInvalidRequest() {
        #expect {
            _ = try AutomatedChromeEngine(backend: FakeBackend()).engine(action: "page", args: ["session": "../x"])
        } throws: { ($0 as? BrowserError)?.kind == .invalidRequest }
    }

    @Test func networkRowsCarryTheRequestIDForResponseBody() throws {
        let transport = AutomatedChromeTransport(
            owner: AutomatedChromeEngine(), backend: FakeBackend(), session: .default, writes: false)
        let rows = try transport.requests()
        #expect(rows.count == 1)
        #expect(rows[0]["id"] as? String == "r1" && rows[0]["status"] as? Int == 200 && rows[0]["type"] as? String == "Document")
    }

    @Test func onlyCDPEnginesCommandsInAnIsolatedWorldAreSent() {
        let allowed: [(String, JSONValue)] = [
            ("Runtime.evaluate", .object(["expression": .string("1"), "contextId": .number(3)])),
            ("Input.dispatchMouseEvent", .object([:])), ("Page.captureScreenshot", .object([:]))
        ]
        for (method, params) in allowed {
            #expect(throws: Never.self) { try BrowserPage.validateHostedEngineCommand(method, params: params) }
        }
        let refused: [(String, JSONValue)] = [
            ("Runtime.evaluate", .object(["expression": .string("document.title")])), ("Runtime.enable", .object([:])),
            ("Page.addScriptToEvaluateOnNewDocument", .object([:])), ("Target.createTarget", .object([:]))
        ]
        for (method, params) in refused {
            #expect(throws: ABError.self) { try BrowserPage.validateHostedEngineCommand(method, params: params) }
        }
    }

    @Test func engineErrorsKeepTheirCodeAndHint() {
        let busy = browserError(ABError(.busy, "session work is busy", hint: "retry", retryable: true))
        #expect(busy.kind == .busy && busy.message == "session work is busy [busy]\nhint: retry")
        #expect(browserError(ABError(.sessionNotFound, "no session")).kind == .missingTab)
        #expect(browserError(ABError(.policyBlocked, "blocked")).kind == .refused)
        #expect(browserError(ABError(.browserCrashed, "gone")).kind == .browser)
    }
}
