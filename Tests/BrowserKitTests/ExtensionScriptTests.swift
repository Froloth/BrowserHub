// chrome-extension/background.js in JavaScriptCore with a fake `chrome` API: what it sends to the debugger, the hello
// to the host, Cancel on the debugging bar, the 5-minute idle detach and the command allowlist. No browser is started.
import Foundation
import JavaScriptCore
import Testing
@testable import BrowserKit

private let fakeChrome = #"""
var calls = [], listeners = {}, store = {local: {}, session: {}}, now = 1000;
Date.now = () => now;
function ev(name) { return {addListener(f) { (listeners[name] = listeners[name] || []).push(f); }}; }
function fire(name, ...args) { for (const f of listeners[name] || []) f(...args); }
var crypto = {randomUUID: () => '12345678-9abc-def0-1234-56789abcdef0'};
var nativePort = {posted: [], onMessage: ev('port.message'), onDisconnect: ev('port.disconnect'), postMessage(m) { this.posted.push(m); }};
function area(name) {
  return {get: async k => ({[k]: store[name][k]}), set: async o => { Object.assign(store[name], o); }};
}
var chrome = {
  runtime: {connectNative(h) { calls.push('connectNative ' + h); return nativePort; }, getManifest: () => ({version: '0.3.0'}), id: 'mkdhchfcbldgnifojkannikdicnnakmd'},
  storage: {local: area('local'), session: area('session')},
  alarms: {create() {}, onAlarm: ev('alarm')},
  tabs: {
    get: async id => ({id}), query: async () => [{id: 7}], onRemoved: ev('tabs.removed'),
    update: async (id, props) => { calls.push('update ' + id + ' ' + JSON.stringify(props)); return {id}; },
    goBack: async id => { calls.push('goBack ' + id); }, goForward: async id => { calls.push('goForward ' + id); },
    reload: async id => { calls.push('reload ' + id); }, remove: async id => { calls.push('remove ' + id); },
  },
  debugger: {
    attach: async t => { calls.push('attach ' + t.tabId); },
    detach: async t => { calls.push('detach ' + t.tabId); },
    sendCommand: async (t, m, p) => { calls.push('send ' + m + (p && p.contextId ? ' ' + p.contextId : '')); return {}; },
    getTargets: async () => [], onDetach: ev('debugger.detach'), onEvent: ev('debugger.event'),
  },
};
function request(id, method, params) { fire('port.message', {id, method, params}); }
function reply(id) { return nativePort.posted.find(m => m.id === id); }
"""#

private final class Extension {
    let js = JSContext()!
    /// `setup` runs after the fake API and before the extension, for example to restore `chrome.storage.session`.
    init(setup: String = "") throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("chrome-extension/background.js"), encoding: .utf8)
        js.exceptionHandler = { _, e in Issue.record("script error: \(e?.toString() ?? "")") }
        js.evaluateScript(fakeChrome)
        js.evaluateScript(setup)
        js.evaluateScript(source)
        settle()
    }
    /// Lets pending promise jobs run: JavaScriptCore drains microtasks after each evaluation.
    func settle() { for _ in 0..<20 { js.evaluateScript("0") } }
    @discardableResult func run(_ code: String) -> JSValue { let v = js.evaluateScript(code)!; settle(); return v }
    func value(_ code: String) -> Any? { js.evaluateScript(code)?.toObject() }
    var calls: [String] { value("calls") as? [String] ?? [] }
    func reply(_ id: String) -> [String: Any]? { value("reply('\(id)')") as? [String: Any] }
}

@Suite struct ExtensionScript {
    @Test func itConnectsToBrowserHubsHostAndSaysHelloWithItsProfile() throws {
        let e = try Extension()
        #expect(e.calls == ["connectNative dev.browserhub.host"])
        let hello = try #require((e.value("nativePort.posted[0]") as? [String: Any])?["hello"] as? [String: Any])
        #expect(hello["profile"] as? String == "123456789abcdef0")
        #expect(e.value("store.local.profile") as? String == "123456789abcdef0")
    }

    @Test func pageScriptsRunOnlyInANamedContextAndRuntimeIsNeverEnabled() throws {
        let e = try Extension()
        e.run("request('1', 'cdp', {method: 'Runtime.evaluate', params: {expression: '1', contextId: 5}})")
        #expect(e.reply("1")?["error"] == nil)
        #expect(e.calls.dropFirst() == ["attach 7", "send Network.enable", "send Runtime.evaluate 5"])
        e.run("request('2', 'cdp', {method: 'Runtime.evaluate', params: {expression: 'window.x = 1'}})")
        e.run("request('3', 'cdp', {method: 'Runtime.enable', params: {}})")
        e.run("request('4', 'cdp', {method: 'Runtime.evaluate', params: {expression: '1', contextId: 5, userGesture: true}})")
        for id in ["2", "3", "4"] { #expect(e.reply(id)?["kind"] as? String == "refused", "\(id)") }
        #expect(!e.calls.contains { $0.contains("Runtime.enable") })
        #expect(e.calls.count == 4)
    }

    @Test func cancelOnTheDebuggingBarStopsBrowserHubInThatTabForGood() throws {
        let e = try Extension()
        e.run("request('1', 'cdp', {method: 'Input.dispatchMouseEvent', params: {type: 'mouseMoved', x: 1, y: 1}})")
        e.run("fire('debugger.detach', {tabId: 7}, 'canceled_by_user')")
        #expect(e.value("store.session.canceled") as? [Int] == [7])
        e.run("request('2', 'cdp', {method: 'Input.dispatchMouseEvent', params: {type: 'mouseMoved', x: 1, y: 1}})")
        let refusal = try #require(e.reply("2"))
        #expect(refusal["kind"] as? String == "refused")
        #expect((refusal["error"] as? String)?.hasPrefix("The user stopped BrowserHub in this tab") == true)
        #expect(e.calls.filter { $0.hasPrefix("attach") } == ["attach 7"], "no second attach")
        // A detach for another reason (the tab closed, another debugger) does not block the tab.
        let other = try Extension()
        other.run("request('1', 'cdp', {method: 'Page.getFrameTree', params: {}})")
        other.run("fire('debugger.detach', {tabId: 7}, 'target_closed')")
        other.run("request('2', 'cdp', {method: 'Page.getFrameTree', params: {}})")
        #expect(other.reply("2")?["error"] == nil)
        #expect(other.calls.filter { $0.hasPrefix("attach") } == ["attach 7", "attach 7"])
    }

    /// Navigation, history, selecting and closing a canceled tab are refused before Chrome is asked to change it.
    @Test func aCanceledTabRefusesEveryChangeBeforeItIsMade() throws {
        let e = try Extension()
        e.run("request('0', 'cdp', {method: 'Page.getFrameTree', params: {}})")
        e.run("fire('debugger.detach', {tabId: 7}, 'canceled_by_user')")
        let requests = [
            "'1', 'navigate', {url: 'https://example.org/'}", "'2', 'back', {}", "'3', 'forward', {}", "'4', 'reload', {}",
            "'5', 'select', {tab: '7'}", "'6', 'close', {tab: '7'}", "'7', 'cdp', {method: 'Page.getFrameTree', params: {}}",
        ]
        for request in requests { e.run("request(\(request))") }
        for id in 1...7 {
            let refusal = e.reply(String(id))
            #expect(refusal?["kind"] as? String == "refused", "request \(id)")
            #expect((refusal?["error"] as? String)?.hasPrefix("The user stopped BrowserHub in this tab") == true)
        }
        #expect(e.calls.dropFirst() == ["attach 7", "send Network.enable", "send Page.getFrameTree"], "no change reached Chrome")
    }

    @Test func otherTabsStillWorkAfterACancel() throws {
        let e = try Extension()
        e.run("request('0', 'cdp', {method: 'Page.getFrameTree', params: {}})")
        e.run("fire('debugger.detach', {tabId: 7}, 'canceled_by_user')")
        e.run("request('1', 'select', {tab: '8'})")
        e.run("request('2', 'navigate', {url: 'https://example.org/'})")
        e.run("request('3', 'reload', {})")
        e.run("request('4', 'close', {tab: '9'})")
        for id in ["1", "2", "3", "4"] { #expect(e.reply(id)?["error"] == nil, "request \(id)") }
        #expect(Array(e.calls.suffix(4)) == [
            #"update 8 {"active":true}"#, #"update 8 {"url":"https://example.org/"}"#, "reload 8", "remove 9",
        ])
    }

    /// The canceled tabs are in `chrome.storage.session`, so a restarted service worker still refuses them.
    @Test func aCancelOutlivesAServiceWorkerRestart() throws {
        let e = try Extension(setup: "store.session.canceled = [7]")
        e.run("request('1', 'reload', {})")
        e.run("request('2', 'cdp', {method: 'Page.getFrameTree', params: {}})")
        for id in ["1", "2"] { #expect(e.reply(id)?["kind"] as? String == "refused", "request \(id)") }
        #expect(e.calls == ["connectNative dev.browserhub.host"], "no reload and no attach")
    }

    @Test func itDetachesAfterFiveIdleMinutes() throws {
        let e = try Extension()
        e.run("request('1', 'cdp', {method: 'Page.getFrameTree', params: {}})")
        e.run("now += 4 * 60 * 1000; fire('alarm')")
        #expect(!e.calls.contains("detach 7"))
        e.run("now += 60 * 1000 + 1; fire('alarm')")
        #expect(e.calls.contains("detach 7"))
    }
}
