// Cases of mac-pilot 6965390 tests/browser-safety-selfcheck.swift, run against BrowserKit at its CDP boundary.
// The production page scripts run on a deterministic DOM in JavaScriptCore; the test records what Chrome would receive.
// No browser is started.
import Foundation
import JavaScriptCore
import Testing
@testable import BrowserKit

/// A tab as Chrome's debugger presents it: Runtime.evaluate runs in JavaScriptCore, Input.* is recorded.
private final class FakeTab: CDPTransport {
    let appName = "fixture"
    let pid: pid_t? = nil
    var world: IsolatedWorld?
    private let js = JSContext()!
    /// Every CDP method sent, in order.
    var sent: [String] = []
    /// Contexts that Runtime.evaluate named.
    var contexts: [Int?] = []
    /// Mouse event types, key event types and inserted text.
    var input: [String] = []
    /// Runs in the page when a mouseMoved arrives (a page that reacts to hover).
    var hover = ""

    @discardableResult func page(_ script: String) -> Any? {
        let value = js.evaluateScript(script)
        if let error = js.exception { js.exception = nil; Issue.record("page script failed: \(error)") }
        return value?.toObject()
    }

    func cdp(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        sent.append(method)
        switch method {
        case "Page.getFrameTree": return ["frameTree": ["frame": ["id": "main"]]]
        case "Page.createIsolatedWorld": return ["executionContextId": 7]
        case "Runtime.evaluate":
            contexts.append(params["contextId"] as? Int)
            let value = js.evaluateScript(params["expression"] as? String ?? "")
            if let error = js.exception {
                js.exception = nil
                return ["exceptionDetails": ["exception": ["value": error.toObject() ?? NSNull(), "description": error.toString() ?? ""]]]
            }
            return ["result": ["value": value?.toObject() ?? NSNull()]]
        case "Input.dispatchMouseEvent":
            let type = params["type"] as? String ?? ""
            input.append(type)
            if type == "mouseMoved" { page(hover) }
            if type == "mousePressed" { page("pressed++; void 0") }
            return [:]
        case "Input.dispatchKeyEvent": input.append("\(params["type"] ?? "") \(params["key"] ?? "")"); return [:]
        case "Input.insertText": input.append("insertText \(params["text"] ?? "")"); return [:]
        default: throw BrowserError(.browser, "Unexpected CDP method \(method)")
        }
    }
    func requests() throws -> [[String: Any]] { [] }
    func tabs() throws -> String { "" }
    func nav(_ action: String, _ argument: String) throws {}
    func quit() throws {}

    init() {
        page("""
            const window = globalThis, crypto = {getRandomValues: a => a.fill(9)};
            const location = {href:'fixture'}, innerHeight = 100, innerWidth = 100;
            const document = {visibilityState:'visible', title:'fixture', readyState:'complete', body:{innerText:'body'},
              querySelectorAll: sel => nodes,
              elementFromPoint: (x,y) => x === 5 && y === 5 ? hit : null};
            const getComputedStyle = el => ({visibility: el.hidden ? 'hidden' : 'visible', display:'block'});
            let scriptClicks = 0, pressed = 0, attributeWrites = 0, focusCalls = 0;
            const nodes = Array.from({length:504}, (_, i) => ({
              ownerDocument:document, tagName:'BUTTON', innerText:'node' + i, isConnected:true,
              left:i === 503 || i === 2 ? 0 : 200, width:10, attrs:{},
              getBoundingClientRect() { return {left:this.left, right:this.left+this.width, top:0, bottom:10, width:this.width, height:10}; },
              getAttribute(k) { return this.attrs[k]; }, setAttribute(k,v) { attributeWrites++; this.attrs[k] = String(v); },
              removeAttribute(k) { attributeWrites++; delete this.attrs[k]; }, matches() { return false; },
              contains(n) { return n === child; }, checkVisibility() { return !this.hidden; },
              scrollIntoView() {}, focus() { focusCalls++; }, click() { scriptClicks++; }
            }));
            const child = {}, overlay = {tagName:'ASIDE', id:'overlay', getAttribute:()=>'', contains:()=>true};
            let hit = nodes[2];
            void 0;
            """)
    }
}

private func expectError(_ kind: BrowserError.Kind, containing text: String, _ operation: () throws -> Void) {
    do { try operation(); Issue.record("expected \(kind) refusal containing \(text)") }
    catch let error as BrowserError {
        #expect(error.kind == kind)
        #expect(error.message.contains(text), "\(error.message)")
    } catch { Issue.record("unexpected error \(error)") }
}

@Suite struct PageReading {
    @Test func viewportElementsAreKeptFirstThenListedInDOMOrderWithCutNotice() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        let page = try readPage(engine)
        let indices = page.elements.compactMap { line -> Int? in
            guard let start = line.range(of: "\"node") else { return nil }
            return Int(line[start.upperBound...].prefix(while: \.isNumber))
        }
        #expect(indices == Array(0...498) + [503])
        #expect(page.text.hasSuffix("The page elements were cut at 500.\n\nText:\nbody"))
    }

    @Test func exactly500ElementsHaveNoCutNotice() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        tab.page("nodes.splice(500); void 0")
        let page = try readPage(engine)
        #expect(page.elements.count == 500)
        #expect(!page.text.contains("were cut"))
    }

    @Test func readingLeavesNothingInThePageAndRunsOnlyInTheIsolatedWorld() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        _ = try readPage(engine)
        _ = try engine.click(2)
        #expect(tab.page("attributeWrites") as? Int == 0)
        #expect(!tab.sent.contains("Runtime.enable"))
        #expect(tab.sent.prefix(2) == ["Page.getFrameTree", "Page.createIsolatedWorld"])
        #expect(tab.contexts.allSatisfy { $0 == 7 }, "\(tab.contexts)")
    }

    @Test func aContextThatIsNotBrowserHubsWorldRunsNothingAndIsReplaced() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        tab.world = IsolatedWorld(context: 3, token: "reused id of another world")
        tab.page("let marker = 0; void 0")
        _ = try engine.evaluate("marker = 1")
        #expect(tab.sent.contains("Page.createIsolatedWorld"))
        #expect(tab.world?.context == 7)
        #expect(tab.page("marker") as? Int == 1, "the expression ran once, in the new world")
    }
}

@Suite struct Clicking {
    private func refusal(_ setup: String, _ text: String, hover: String = "", input expected: [String] = []) throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.hover = hover
        tab.page(setup)
        expectError(.refused, containing: text) { _ = try engine.click(2) }
        #expect(tab.input == expected, "input for \(text)")
        #expect(tab.page("pressed + scriptClicks") as? Int == 0)
    }

    @Test func coveredElementIsRefusedBeforeInput() throws { try refusal("hit = overlay; void 0", "aside#overlay") }
    @Test func elementCoveredOnHoverIsRefusedAfterOnlyAMove() throws {
        try refusal("hit = nodes[2]; void 0", "aside#overlay", hover: "hit = overlay; void 0", input: ["mouseMoved"])
    }
    @Test func hiddenElementIsRefused() throws { try refusal("nodes[2].hidden = true", "hidden") }
    @Test func sizelessElementIsRefused() throws { try refusal("nodes[2].width = 0", "no size") }
    @Test func hiddenTabIsRefusedWithoutAScriptClick() throws {
        try refusal("document.visibilityState = 'hidden'; hit = child; void 0", "not shown")
    }

    @Test func detachedElementIsRefusedAsMissing() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.page("nodes[2].isConnected = false")
        expectError(.refused, containing: "No element 2") { _ = try engine.click(2) }
        #expect(tab.input.isEmpty)
    }

    @Test func descendantHitClicksWithRealMouseEventsOnly() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.page("hit = child; void 0")
        #expect(try engine.click(2) == "clicked at (5, 5)")
        #expect(tab.input == ["mouseMoved", "mousePressed", "mouseReleased"])
        #expect(tab.page("scriptClicks + focusCalls") as? Int == 0)
    }
}

@Suite struct Filling {
    @Test func fillClicksSelectsAllAndInsertsTrustedText() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        tab.page("nodes[2].tagName = 'INPUT'; nodes[2].type = 'text'; void 0")
        _ = try readPage(engine)
        #expect(try engine.fill(2, "안녕 hello") == "filled")
        #expect(tab.input == ["mouseMoved", "mousePressed", "mouseReleased", "rawKeyDown a", "keyUp a", "insertText 안녕 hello"])
        #expect(tab.page("scriptClicks + focusCalls + attributeWrites") as? Int == 0)
    }

    @Test func emptyTextIsDeletedWithBackspace() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        tab.page("nodes[2].tagName = 'TEXTAREA'; void 0")
        _ = try readPage(engine)
        _ = try engine.fill(2, "")
        #expect(tab.input.suffix(2) == ["rawKeyDown Backspace", "keyUp Backspace"])
    }

    @Test func coveredFieldIsRefusedBeforeInput() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        tab.page("nodes[2].tagName = 'INPUT'; nodes[2].type = 'text'; hit = overlay; void 0")
        _ = try readPage(engine)
        expectError(.refused, containing: "aside#overlay") { _ = try engine.fill(2, "x") }
        #expect(tab.input.isEmpty)
    }

    @Test func selectMenuAndButtonsAreRefusedWithoutInput() throws {
        let tab = FakeTab(), engine = CDPEngine(tab)
        tab.page("nodes[2].tagName = 'SELECT'; nodes[2].selectedOptions = []; void 0")
        _ = try readPage(engine)
        expectError(.unsupported, containing: "select menu") { _ = try engine.fill(2, "x") }
        expectError(.invalidRequest, containing: "not a text field") { _ = try engine.fill(3, "x") }
        #expect(tab.input.isEmpty)
    }
}

@Suite struct OwnedDevTools {
    @Test func loopbackEndpointsOnTheOwnedPortAreAccepted() throws {
        for host in ["localhost", "127.0.0.1", "[::1]"] { _ = try ownedDebuggerURL("ws://\(host):49152/test", port: 49152) }
    }
    @Test func otherEndpointsAreRefused() {
        for address in ["ws://example.org:49152/x", "ws://localhost.example:49152/x", "ws://localhost:9222/x",
                        "ws://127.0.0.1@other:49152/x", "ws://user@localhost:49152/x", "http://localhost:49152/x"] {
            expectError(.refused, containing: "loopback") { _ = try ownedDebuggerURL(address, port: 49152) }
        }
    }
    @Test func selectedTargetIsFoundAndAMissingOneIsAMissingTab() throws {
        let pages: [[String: Any]] = [["targetId": "other"], ["targetId": "selected"]]
        #expect(try selectedDevToolsPage("selected", in: pages)["targetId"] as? String == "selected")
        for id in [nil, "closed"] { expectError(.missingTab, containing: "tabs, open, or select_tab") { _ = try selectedDevToolsPage(id, in: pages) } }
    }
}

@Suite struct ToolContract {
    @Test func verifyIsRefusedBeforeAnyEngineRuns() {
        let home = BrowserHome(folder: FileManager.default.temporaryDirectory.appendingPathComponent("bh-\(UUID().uuidString)"))
        let tool = BrowserTool(devTools: DevToolsEngines(home: home))
        expectError(.unsupported, containing: "decision service") {
            _ = try tool.call(["action": "click", "engine": "devtools", "element": 1, "verify": ["questions": ["done?"]]])
        }
        #expect(!FileManager.default.fileExists(atPath: home.devToolsProfile.path), "no Chrome profile was made")
    }
    @Test func missingExtensionAndUnknownEngineAreRefused() {
        let home = BrowserHome(folder: URL(fileURLWithPath: "/nonexistent"))
        let tool = BrowserTool(devTools: DevToolsEngines(home: home), extensions: ExtensionEngines(home: home))
        expectError(.unsupported, containing: "devtools") { _ = try tool.call(["action": "page", "engine": "extension"]) }
        expectError(.invalidRequest, containing: "engine is") { _ = try tool.call(["action": "page", "engine": "webdriver"]) }
    }
    @Test func quitWithoutAnOwnedChromeStartsNothing() {
        let home = BrowserHome(folder: FileManager.default.temporaryDirectory.appendingPathComponent("bh-\(UUID().uuidString)"))
        expectError(.browser, containing: "no running devtools Chrome") { _ = try BrowserTool(devTools: DevToolsEngines(home: home)).call(["action": "quit", "engine": "devtools"]) }
        #expect(!FileManager.default.fileExists(atPath: home.devToolsProfile.path))
    }
}
