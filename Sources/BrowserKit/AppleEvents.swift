// The apple_events engine: the user's own Chrome, other Chromium browsers or Safari, through AppleScript.
// Tabs and the AppleScript text follow mac-pilot 6965390 mac-cu-src/Browser.swift AppleEventsBrowser (see
// THIRD_PARTY_NOTICES.md). Page access is new: scripts leave nothing in the page (AppleEventsPage.swift), element numbers
// live here, and click, fill and key are macOS input events at the element's place on screen (AppleEventsInput.swift).
import AppKit
import JavaScriptCore

/// A browser that the apple_events engine drives.
public struct AppleBrowser: Equatable, Sendable {
    public let bundleID: String
    public let name: String
    /// Safari's AppleScript terms (`current tab`, `do JavaScript`, `name`); otherwise Chrome's.
    public var safari: Bool { bundleID.hasPrefix("com.apple.Safari") }

    private static let known: [String: (String, String)] = [
        "chrome": ("com.google.Chrome", "Google Chrome"), "google chrome": ("com.google.Chrome", "Google Chrome"),
        "safari": ("com.apple.Safari", "Safari"), "chromium": ("org.chromium.Chromium", "Chromium"),
        "brave": ("com.brave.Browser", "Brave Browser"), "brave browser": ("com.brave.Browser", "Brave Browser"),
        "edge": ("com.microsoft.edgemac", "Microsoft Edge"), "microsoft edge": ("com.microsoft.edgemac", "Microsoft Edge"),
        "vivaldi": ("com.vivaldi.Vivaldi", "Vivaldi"), "arc": ("company.thebrowser.Browser", "Arc"),
        "opera": ("com.operasoftware.Opera", "Opera"),
    ]

    /// The browser for the `browser` argument: a name ("Safari", "chrome") or a bundle ID. Default Chrome.
    public static func resolve(_ wanted: String?) throws -> AppleBrowser {
        let text = (wanted ?? "com.google.Chrome").trimmingCharacters(in: .whitespacesAndNewlines)
        var resolved: AppleBrowser?
        if let (id, name) = known[text.lowercased()] { resolved = AppleBrowser(bundleID: id, name: name) }
        else if text.contains(".") {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: text)
            resolved = AppleBrowser(bundleID: text, name: url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? text)
        } else {
            for folder in ["/Applications", NSHomeDirectory() + "/Applications"] {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(text + ".app")
                if let id = Bundle(url: url)?.bundleIdentifier { resolved = AppleBrowser(bundleID: id, name: text); break }
            }
        }
        guard let resolved else { throw BrowserError(.invalidRequest, "No browser named \"\(text)\". Use its bundle ID, for example com.google.Chrome or com.apple.Safari.") }
        if resolved.bundleID.hasPrefix("org.mozilla.") {
            throw BrowserError(.unsupported, "Firefox cannot run JavaScript through Apple Events. Use \"engine\": \"devtools\".")
        }
        return resolved
    }

    /// Where the user allows JavaScript from Apple Events in this browser.
    var javaScriptSetting: String {
        safari ? "Safari > Settings > Advanced > Show features for web developers, then Develop > Allow JavaScript from Apple Events"
               : "View > Developer > Allow JavaScript from Apple Events"
    }
}

/// An AppleScript string literal for `text`.
func appleScriptString(_ text: String) -> String {
    "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

/// The tool error for an AppleScript error of `browser`. `javascript` is true for a JavaScript command, whose refusal
/// with error 12 or a message about JavaScript means the browser's "Allow JavaScript from Apple Events" is off. The
/// message is localized (Chrome in Korean says "자바스크립트"), so the number decides first.
func appleEventsError(number: Int, message: String, browser: AppleBrowser, javascript: Bool, seconds: Int = 20) -> BrowserError {
    switch number {
    case -1743:
        return BrowserError(.refused, "macOS did not allow Apple Events to \(browser.name). The user turns on \(browser.name) for the app that runs BrowserHub in System Settings > Privacy & Security > Automation.")
    case -1712:
        return BrowserError(.timeout, "\(browser.name) did not answer in \(seconds) seconds. A dialog may be open in the page; hand it to the user.")
    case -600, -609:
        return BrowserError(.browser, "\(browser.name) is not running.")
    case -1728, -1719:
        return BrowserError(.missingTab, "\(browser.name) has no window or tab for this. Open one with the open action. (\(message))")
    default: break
    }
    let lower = message.lowercased()
    if javascript, number == 12 || lower.contains("javascript") || message.contains("자바스크립트") || lower.contains("p=applescript") {
        return BrowserError(.unsupported, "\(browser.name) does not allow JavaScript from Apple Events, so BrowserHub can use its tabs but not read or use pages. The user turns it on in \(browser.javaScriptSetting). Ask the user first; it is a browser setting. Or use \"engine\": \"devtools\".")
    }
    return BrowserError(.browser, "\(browser.name): \(message) (\(number))")
}

/// How the engine reaches the browser: AppleScript in its tell block, and JavaScript in the front window's tab.
protocol AppleEventsChannel: AnyObject {
    /// Runs AppleScript `body` inside a tell block of the browser, waiting at most `seconds`.
    func script(_ body: String, seconds: Int) throws -> String
    /// Runs `source` in the selected tab of the front window and returns its string result, waiting at most `seconds`.
    func javascript(_ source: String, seconds: Int) throws -> String
}

extension AppleEventsChannel {
    func script(_ body: String) throws -> String { try script(body, seconds: 20) }
    func javascript(_ source: String) throws -> String { try javascript(source, seconds: 20) }
}

/// How long BrowserHub waits for a read-only script before it asks once more (migration plan, live-20: Chrome now and
/// then leaves one `execute javascript` unanswered and answers the next at once).
let readOnlySeconds = 5

/// One thread with a running run loop that runs every AppleScript of the process, one at a time, as osascript runs
/// them on its main thread. The daemon's main thread waits in accept(), so it cannot be that thread; a client's own
/// thread has no run loop (live-18: Chrome answered osascript at once while an AppleEvent sent from a client thread got
/// no answer for 20 seconds).
final class AppleScriptThread: Thread {
    static let shared: AppleScriptThread = {
        let t = AppleScriptThread(); t.name = "BrowserHub AppleScript"; t.start(); t.ready.wait(); return t
    }()
    private let ready = DispatchSemaphore(value: 0)
    private var loop: CFRunLoop?

    override func main() {
        loop = CFRunLoopGetCurrent()
        // A source keeps the run loop running while there is no work.
        var context = CFRunLoopSourceContext()
        CFRunLoopAddSource(loop, CFRunLoopSourceCreate(nil, 0, &context), .defaultMode)
        ready.signal()
        while true { CFRunLoopRunInMode(.defaultMode, 1e9, false) }
    }

    /// Runs `work` on this thread and waits for it.
    func sync<T>(_ work: @escaping () -> T) -> T {
        if Thread.current === self { return work() }
        var result: T?
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { result = work(); done.signal() }
        CFRunLoopWakeUp(loop)
        done.wait()
        return result!
    }
}

/// NSAppleScript, one call at a time, on the AppleScript thread.
final class AppleScriptChannel: AppleEventsChannel {
    let browser: AppleBrowser
    init(_ browser: AppleBrowser) { self.browser = browser }

    private func run(_ body: String, javascript: Bool, seconds: Int = 20) throws -> String {
        let source = "with timeout of \(seconds) seconds\ntell application id \(appleScriptString(browser.bundleID))\n\(body)\nend tell\nend timeout"
        let (out, error): (String, NSDictionary?) = AppleScriptThread.shared.sync {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            return (result?.stringValue ?? "", error)
        }
        guard let error else { return out }
        throw appleEventsError(number: error[NSAppleScript.errorNumber] as? Int ?? 0, message: error[NSAppleScript.errorMessage] as? String ?? "\(error)",
                               browser: browser, javascript: javascript, seconds: seconds)
    }
    func script(_ body: String, seconds: Int) throws -> String { try run(body, javascript: false, seconds: seconds) }
    func javascript(_ source: String, seconds: Int) throws -> String {
        try run(browser.safari ? "do JavaScript \(appleScriptString(source)) in current tab of front window"
                               : "execute active tab of front window javascript \(appleScriptString(source))", javascript: true, seconds: seconds)
    }
}

/// The apple_events engines of one owner, one per browser, sharing element numbers between that owner's sessions.
public final class AppleEventsEngines {
    private var engines: [String: AppleEventsEngine] = [:]
    private let lock = NSLock()
    public init() {}

    func engine(browser wanted: String?) throws -> AppleEventsEngine {
        let browser = try AppleBrowser.resolve(wanted)
        return lock.withLock {
            if let engine = engines[browser.bundleID] { return engine }
            let engine = AppleEventsEngine(browser: browser, channel: AppleScriptChannel(browser), desktop: MacDesktop())
            engines[browser.bundleID] = engine
            return engine
        }
    }
}

/// Decides whether `code` of the `js` action is one expression or a function body, with JavaScriptCore's parser, so the
/// page never runs `eval`. Throws for code that is neither.
func jsCodeIsExpression(_ code: String) throws -> Bool {
    let context = JSGlobalContextCreate(nil)
    defer { JSGlobalContextRelease(context) }
    func parses(_ source: String) -> String? {
        let text = JSStringCreateWithUTF8CString(source)
        defer { JSStringRelease(text) }
        var exception: JSValueRef?
        if JSCheckScriptSyntax(context, text, nil, 1, &exception) { return nil }
        return exception.flatMap { JSValueToStringCopy(context, $0, nil) }.map { s in defer { JSStringRelease(s) }; return JSStringCopyCFString(nil, s) as String } ?? "syntax error"
    }
    if parses("(() => (\n\(code)\n))") == nil { return true }
    if let error = parses("(() => { 'use strict';\n\(code)\n})") {
        throw BrowserError(.invalidRequest, "The code is not JavaScript that BrowserHub can run: \(error). Give one expression, or statements that return a value.")
    }
    return false
}

/// The apple_events engine for one browser. Page scripts leave nothing in the page; click, fill and key are macOS input
/// events at the element's place on screen, after checks that refuse before any input.
public final class AppleEventsEngine: BrowserEngine {
    public let browser: AppleBrowser
    let channel: AppleEventsChannel
    let desktop: AppleDesktop
    /// Read-only scripts that got no answer in `readOnlySeconds` and were sent once more during the current call.
    private var retried: [String] = []
    private let retriedLock = NSLock()

    /// Takes the note about read-only scripts sent again since the last call, for the tool's answer; nil when none.
    public func takeRetryNote() -> String? {
        let names = retriedLock.withLock { defer { retried = [] }; return retried }
        return names.isEmpty ? nil : "Note: \(browser.name) did not answer \(names.joined(separator: ", ")) in \(readOnlySeconds) seconds; BrowserHub asked once more and got the answer."
    }

    /// Sends a request that only reads (no input, no scrolling, nothing the page or browser keeps): a page script, or an
    /// AppleScript property read such as the front window's ID or the tab list. When the browser does not answer in
    /// `readOnlySeconds`, it is sent once more; a second silence is the error. Nothing that changes state is retried.
    private func readOnly(_ what: String, _ send: (Int) throws -> String) throws -> String {
        do { return try send(readOnlySeconds) }
        catch let error as BrowserError where error.kind == .timeout {
            retriedLock.withLock { retried.append(what) }
            do { return try send(readOnlySeconds) }
            catch let again as BrowserError where again.kind == .timeout {
                retriedLock.withLock { _ = retried.popLast() }
                throw BrowserError(.timeout, "\(browser.name) did not answer \(what) in \(readOnlySeconds) seconds, nor when BrowserHub asked once more. A dialog may be open in the page; hand it to the user.")
            }
        }
    }

    /// The ID of the front window when the page was read last (window contract: element actions go only to it).
    private var pageWindow: String?

    /// The front window's ID (only the ID; no title, URL or content), by the read-only rule, or why it could not be
    /// read (also after the second try), which refuses element actions.
    private func frontWindowID() -> Result<String, BrowserError> {
        do {
            let id = try readOnly("the front window's ID") { try channel.script("id of front window", seconds: $0) }.trimmingCharacters(in: .whitespacesAndNewlines)
            return id.isEmpty ? .failure(BrowserError(.browser, "no ID")) : .success(id)
        } catch let error as BrowserError { return .failure(error) }
        catch { return .failure(BrowserError(.browser, "\(error)")) }
    }

    /// The window whose ID the window contract checked last before input, found on screen, when its accessibility
    /// element is the browser's main window (AppleScript's front window): later checks in the same action may ask
    /// accessibility instead of the browser. nil when that could not be pinned.
    private var pinnedTarget: ScreenTarget?

    /// The window contract: click, fill and key go only to the window whose page BrowserHub read last. No page read yet,
    /// a different front window, or one whose ID cannot be read, is refused before any input.
    private func checkPageWindow() throws {
        guard let pageWindow else {
            throw BrowserError(.refused, "BrowserHub has not read a page in \(browser.name) yet, so it does not know which window the input would go to and sent no input. Read the page first with the page action.")
        }
        guard !pageWindow.isEmpty else {
            throw BrowserError(.refused, "BrowserHub could not read which \(browser.name) window is in front when it read the page, so it sent no input. Read the page again with the page action.")
        }
        let front: String
        switch frontWindowID() {
        case .success(let id): front = id
        case .failure(let error):
            // The reason stays in the text: a browser that did not answer twice is told as such.
            let reason = error.message.replacingOccurrences(of: " A dialog may be open in the page; hand it to the user.", with: "")
            let why = error.kind == .timeout ? " (\(reason.hasSuffix(".") ? String(reason.dropLast()) : reason))" : ""
            throw BrowserError(.refused, "BrowserHub could not read which \(browser.name) window is in front\(why), so it sent no input. Read the page again with the page action.")
        }
        guard front == pageWindow else {
            throw BrowserError(.refused, "The front \(browser.name) window is not the one whose page BrowserHub read, so it sent no input. Read the page again with the page action.")
        }
    }

    /// The input the current click, fill or key has sent so far; nil outside one.
    private var sent: [String]?

    /// Runs click, fill or key. When it stops after some input went out, the error says which input (also in `sent`,
    /// shown as effect partial), so "sent no input" is never said after a click or a key.
    private func recordingInput<T>(_ action: String, _ body: () throws -> T) throws -> T {
        if sent != nil { return try body() }  // fill's own click
        sent = []; pinnedTarget = nil
        defer { sent = nil; pinnedTarget = nil }
        do { return try body() }
        catch let error as BrowserError {
            guard let done = sent, !done.isEmpty else { throw error }
            let missing: String
            switch action {
            case "fill": missing = done.contains { $0.hasPrefix("typed") || $0 == "pressed Backspace" } ? "" : "; it typed nothing"
            case "click": missing = done.contains { $0.hasPrefix("clicked") } ? "" : "; it did not click"
            default: missing = done.contains { $0.hasPrefix("pressed") } ? "" : "; it pressed no key"
            }
            let message = error.message.replacingOccurrences(of: "sent no input", with: "sent no more input")
            throw BrowserError(error.kind, message + " Already sent in this \(action): \(done.joined(separator: ", "))\(missing).", sent: done)
        }
    }
    private func record(_ input: String) { sent?.append(input) }

    /// How long fill reads the selection again after cmd+a before it refuses.
    var selectionWait: TimeInterval = 0.5
    private var numbers = PageNumbers()

    init(browser: AppleBrowser, channel: AppleEventsChannel, desktop: AppleDesktop) {
        (self.browser, self.channel, self.desktop) = (browser, channel, desktop)
    }
    public var appName: String { browser.name }
    public var pid: pid_t? { desktop.pid(of: browser.bundleID) }

    // MARK: Tabs

    public func tabs() throws -> String {
        let s = browser.safari
        let raw = try readOnly("the tab list") { try channel.script("""
            set out to ""
            -- Inside a browser's tell block, the word tab names its tab class, not the character.
            set sep to character id 9
            repeat with w from 1 to count of windows
              try
                set a to \(s ? "index of current tab of window w" : "active tab index of window w")
                repeat with t from 1 to count of tabs of window w
                  set out to out & (w as text) & "." & (t as text) & sep & ((t = a) as text) & sep & (\(s ? "name" : "title") of tab t of window w) & sep & (URL of tab t of window w) & linefeed
                end repeat
              end try
            end repeat
            out
            """, seconds: $0) }
        let lines = raw.split(separator: "\n").map { l -> String in
            let f = l.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            return f.count >= 4 ? "\(f[0])\(f[1] == "true" ? " *" : "") \(f[2]) — \(f[3])" : String(l)
        }
        return lines.isEmpty ? "No open tabs." : "Tabs (window.tab, * = shown in its window; window 1 is the front window):\n" + lines.joined(separator: "\n")
    }

    private func windowTab(_ tab: String) throws -> (Int, Int) {
        let p = tab.split(separator: ".").compactMap { Int($0) }
        guard p.count == 2 else { throw BrowserError(.invalidRequest, "tab is \"window.tab\" from the tabs action, for example \"1.2\".") }
        return (p[0], p[1])
    }

    public func nav(_ action: String, _ argument: String) throws {
        let s = browser.safari, current = s ? "current tab of front window" : "active tab of front window", url = appleScriptString(argument)
        switch action {
        case "open":
            _ = try channel.script(s ? "if (count of documents) = 0 then make new document\ntell front window to set current tab to (make new tab with properties {URL:\(url)})"
                                     : "if (count of windows) = 0 then make new window\ntell front window to make new tab with properties {URL:\(url)}")
        case "navigate": _ = try channel.script("set URL of \(current) to \(url)")
        case "select_tab":
            let (w, t) = try windowTab(argument)
            _ = try channel.script((s ? "set current tab of window \(w) to tab \(t) of window \(w)" : "set active tab index of window \(w) to \(t)") + "\nset index of window \(w) to 1")
        case "close_tab": let (w, t) = try windowTab(argument); _ = try channel.script("close tab \(t) of window \(w)")
        case "reload" where s: _ = try channel.script("set URL of \(current) to (URL of \(current))")
        case "back" where s, "forward" where s:
            // Safari has no AppleScript command for history; this one call returns at once and leaves nothing behind.
            _ = try evaluate("history.\(action)()")
        default: _ = try channel.script("tell \(current) to \(action == "back" ? "go back" : action == "forward" ? "go forward" : "reload")")
        }
    }

    public func quit() throws {
        throw BrowserError(.unsupported, "quit is for the devtools engine. BrowserHub does not close the user's browser.")
    }

    // MARK: Page

    /// Runs one of BrowserHub's own scripts, which return JSON text. `readOnly` names a script that only reads, which
    /// may be sent once more when the browser does not answer.
    private func run(_ script: String, readOnly what: String? = nil) throws -> Any? {
        let raw = try what.map { what in try readOnly(what) { try channel.javascript(script, seconds: $0) } } ?? channel.javascript(script)
        guard let data = raw.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw BrowserError(.browser, "No result from the page (\(raw.isEmpty ? "empty" : String(raw.prefix(80)))). Pages such as chrome:// and the browser's own pages do not run JavaScript.")
        }
        return value
    }

    /// Reads the page and numbers its elements here, keyed by the document.
    public func pageData(textLimit: Int) throws -> [String: Any] {
        let window = try? frontWindowID().get()
        guard var page = try run(applePageScript(textLimit: textLimit), readOnly: "the page read") as? [String: Any], let document = page.str("documentID") else {
            throw BrowserError(.browser, "No page read from \(browser.name).")
        }
        let items = (page["items"] as? [[Any]] ?? []).compactMap { item -> (index: Int, key: String, line: String)? in
            guard item.count == 3, let index = item[0] as? Int, let key = item[1] as? String, let line = item[2] as? String else { return nil }
            return (index, key, line)
        }
        pageWindow = window ?? ""  // empty: unreadable, so element actions are refused
        let numbered = numbers.number(document: document, items.map { ($0.index, $0.key) }, truncated: page.bool("truncated") == true)
        page["elements"] = zip(numbered, items).map { "\($0) \($1.line)" }
        page["items"] = nil
        return page
    }

    /// Runs `body` on element `number` of the page read last, found again by the rule of `ElementRef`. A body that only
    /// reads (`readOnly` names it) may be sent once more when the browser does not answer.
    func onElement(_ number: Int, _ body: String, readOnly what: String? = nil) throws -> Any? {
        let refs = numbers.refs(number)
        guard !refs.isEmpty else { throw BrowserError(.refused, "No element \(number). Read the page again with the page action.") }
        let source = appleElementScript(number, refs: refs, body)
        return try appleScriptValue(try what.map { what in try readOnly("\(what) of element \(number)") { try channel.javascript(source, seconds: $0) } }
                                    ?? channel.javascript(source))
    }

    /// Evaluates `code` in the front tab and returns its JSON value: BrowserHub's own reads, and the `js` action in
    /// Chrome (`runJS`). Chrome runs it in an isolated world (DOM only); Safari in the page's main world. Code that adds
    /// globals is an error, and the names are removed again, because pages can see them.
    public func evaluate(_ code: String) throws -> Any? { try evaluate(code, readOnly: nil) }

    /// `evaluate` for BrowserHub's own fixed reads, which `what` names: sent once more when the browser does not answer.
    private func evaluate(_ code: String, readOnly what: String?) throws -> Any? {
        let script = appleJSWrapper(code, expression: try jsCodeIsExpression(code))
        guard let out = try run(script, readOnly: what) as? [String: Any] else { throw BrowserError(.browser, "No result from the page.") }
        if let added = out["added"] as? [String], !added.isEmpty {
            _ = try? channel.javascript("(() => { for (const k of \(json(added).replacingOccurrences(of: "\n", with: ""))) delete globalThis[k]; return ''; })()")
            throw BrowserError(.javascript, "The code added \(added.joined(separator: ", ")) to the page's global object, which pages can see; BrowserHub removed it. Keep values in local variables. Result: \(json(out["value"] ?? out["error"]))")
        }
        if let error = out.str("error") { throw BrowserError(.javascript, "JavaScript error: \(error)") }
        return out["value"]
    }

    /// The `js` action. Safari runs Apple Events JavaScript only in the page's main world, where the caller's code could
    /// leave values the page sees, so it is refused there (migration plan decision Q3). BrowserHub's own reads still run:
    /// they are fixed expressions that keep nothing. Chrome runs the code in its isolated world.
    public func runJS(_ code: String) throws -> Any? {
        guard !browser.safari else {
            throw BrowserError(.refused, "js is refused in Safari: Safari runs Apple Events JavaScript in the page's own main world, where code can leave traces the page sees. Use page to read it, or use Chrome (isolated world) or engine devtools.")
        }
        return try evaluate(code)
    }

    public func network(filter: String?, limit: Int) throws -> String {
        let rows = try evaluate("performance.getEntries().filter(e => e.entryType === 'navigation' || e.entryType === 'resource').map(e => [e.entryType === 'navigation' ? 'document' : e.initiatorType, e.responseStatus || '', Math.round(e.duration), e.transferSize, e.name])", readOnly: "the request list") as? [[Any]] ?? []
        let lines = rows.map { $0.map { "\($0)" } }.filter { $0.count == 5 && (filter == nil || $0[4].localizedCaseInsensitiveContains(filter!)) }.suffix(limit)
            .map { "\($0[0]) status=\($0[1].isEmpty ? "?" : $0[1]) \($0[2])ms \($0[3])B \($0[4])" }
        return listing("Requests of this page from the browser's performance records (no headers or bodies; use engine devtools for those):", Array(lines))
    }
    public func responseBody(_ requestID: String) throws -> String {
        throw BrowserError(.unsupported, "response_body needs \"engine\": \"devtools\" (a separate Chrome that BrowserHub starts).")
    }
    /// Console messages need a wrapper around the page's console, which pages can see, so BrowserHub does not collect them.
    public func console(limit: Int) throws -> String {
        throw BrowserError(.unsupported, "console needs a wrapper around the page's console, which pages can detect. BrowserHub does not read console messages; read page state with page (or js in Chrome).")
    }
    public func cookies() throws -> String {
        listing("Cookies that the page can read (not HttpOnly; use engine devtools for all):",
                (try evaluate("document.cookie", readOnly: "the cookie read") as? String ?? "").split(separator: ";").map { cookie in
                    let pair = cookie.trimmingCharacters(in: .whitespaces), value = pair.drop { $0 != "=" }.dropFirst()
                    return value.count > 60 ? String(pair.prefix(pair.count - value.count)) + String(value.prefix(60)) + "…" : pair
                })
    }

    public func screenshot() throws -> String? {
        let page = try viewport()
        return try desktop.capture(try desktop.locate(pid: try running(), page: page))
    }

    // MARK: Input

    private func running() throws -> pid_t {
        guard let pid else { throw BrowserError(.browser, "\(browser.name) is not running.") }
        return pid
    }

    /// The viewport of the front tab, for `key` and `screenshot`: no element, the center of the page.
    private func viewport() throws -> PageViewport {
        guard let v = try run("""
            (() => JSON.stringify(document.visibilityState !== 'visible' ? {refused: 'The tab is not shown. Select it with select_tab and show its window.'} :
              {x: innerWidth / 2, y: innerHeight / 2, width: innerWidth, height: innerHeight, scale: visualViewport ? visualViewport.scale : 1,
               url: location.href.split('#')[0], document: String(performance.timeOrigin)}))()
            """, readOnly: "the viewport read") as? [String: Any] else { throw BrowserError(.browser, "No page in \(browser.name).") }
        if let refused = v.str("refused") { throw BrowserError(.refused, refused) }
        return try PageViewport(v)
    }

    private func hitTest(_ number: Int, scroll: Bool) throws -> PageViewport {
        // With scroll the script may scroll the page, so only the hit test without it is sent again.
        let value = try onElement(number, appleHitTestBody(number, scroll: scroll), readOnly: scroll ? nil : "the hit test")
        guard let v = value as? [String: Any] else { throw BrowserError(.refused, "Could not hit-test element \(number).") }
        return try PageViewport(v)
    }

    /// Clicks the center of element `number` with macOS mouse events. Refuses before any input an element that changed,
    /// is hidden, sizeless or covered in the page, a tab that is not shown, a page whose place on screen BrowserHub cannot
    /// confirm, and a point where another window covers the browser. After the pointer moves there, the element must
    /// still be the hit at the same point.
    public func click(_ number: Int) throws -> String {
        try recordingInput("click") { try clickElement(number) }
    }

    private func clickElement(_ number: Int) throws -> String {
        let pid = try running()
        try checkPageWindow()
        let page = try hitTest(number, scroll: true)
        let target = try desktop.locate(pid: pid, page: page)
        let point = try target.screenPoint(page)
        try checkPageWindow()
        // The front window has the page's ID; when the window found on screen is the browser's main window, the two are
        // the same window and later checks in this action can ask accessibility.
        pinnedTarget = desktop.isMainWindow(target) ? target : nil
        if try desktop.bringForward(target, at: point) { record("brought the \(browser.name) window forward") }
        try desktop.move(to: point)
        record("moved the pointer to element \(number)")
        let after = try hitTest(number, scroll: false)
        guard after.x == page.x, after.y == page.y, after.document == page.document else {
            throw BrowserError(.refused, "Element \(number) moved when the pointer reached it. Read the page again.")
        }
        try desktop.click(at: point, in: target)
        record("clicked element \(number)")
        return String(format: "clicked at (%.0f, %.0f)", page.x.rounded(.towardZero), page.y.rounded(.towardZero))
    }

    /// Replaces the text of a text field as a person does: a real click on it, cmd+a (confirmed to select the whole
    /// text), then the text typed as key events (Backspace for empty text). Select menus and line breaks in one-line fields are refused before any input.
    public func fill(_ number: Int, _ text: String) throws -> String {
        try recordingInput("fill") { try fillField(number, text) }
    }

    private func fillField(_ number: Int, _ text: String) throws -> String {
        let kind = try onElement(number, appleFieldKindBody, readOnly: "the field check") as? String
        switch kind {
        case "field" where text.contains(where: \.isNewline):
            throw BrowserError(.invalidRequest, "Element \(number) is a one-line field; a line break would press Return. Fill it without line breaks and use key Enter to submit.")
        case "field", "multiline": break
        case "select": throw BrowserError(.unsupported, "fill cannot choose an option of a select menu with trusted input. Click it and use key (ArrowDown, Enter).")
        default: throw BrowserError(.invalidRequest, "Element \(number) is not a text field.")
        }
        try desktop.checkTyping(text)
        try checkPageWindow()
        _ = try clickElement(number)
        guard try onElement(number, appleFocusBody, readOnly: "the focus check") as? Bool == true else {
            throw BrowserError(.refused, "Element \(number) did not take the keyboard focus after the click, so BrowserHub typed nothing.")
        }
        let pid = try running()
        let checkedBy = try checkWindowAfterClick()
        try desktop.key("cmd+a", pid: pid)
        record("pressed cmd+a")
        let disagreement = try checkSelectedAll(number, pid: pid).map { " (\($0))" } ?? ""
        if text.isEmpty { try desktop.key("Backspace", pid: pid); record("pressed Backspace") }
        else { try desktop.type(text, pid: pid); record("typed the text") }
        let note = disagreement + checkedBy
        guard let value = try onElement(number, appleValueBody, readOnly: "the value read") as? String else { return "filled" + note }
        return (value == text ? "filled" : "typed; the field now shows \"\(value.prefix(80))\"") + note
    }

    /// The window contract again after fill's click, before any key: by accessibility when the click's window was
    /// pinned (the browser is the front app and its focused window is that window, by element, frame and window number),
    /// so the browser is not asked while it handles the click (live-24 and live-25: it did not answer then). When
    /// accessibility cannot tell, the browser is asked for the front window's ID as before. Returns a note for the
    /// result when the browser was asked; another window or app in front is refused.
    private func checkWindowAfterClick() throws -> String {
        if let target = pinnedTarget, let same = desktop.focusedWindowIsTarget(target) {
            guard same else {
                throw BrowserError(.refused, "The window that takes keys is not the \(browser.name) window whose page BrowserHub read, so it sent no input. Read the page again with the page action.")
            }
            return ""
        }
        try checkPageWindow()
        return " (window checked with \(browser.name) after the click)"
    }

    /// Refuses, before typing, a field whose text cmd+a did not select: typing would add to the old text. The browser
    /// may handle cmd+a after it was posted, so the selection is read again for up to `selectionWait` seconds. Chrome
    /// reads it both by accessibility and in its isolated world, and the isolated world decides when it answers; Safari
    /// reads it by accessibility only (its scripts run in the page's main world). When cmd+a selected nothing, the
    /// selection is set to the whole text by accessibility, as assistive software does, and read again. Returns a note
    /// for the result when accessibility made the selection or the two answers disagree; a refusal names the answers.
    private func checkSelectedAll(_ number: Int, pid: pid_t) throws -> String? {
        var ax: TextSelection?, page: TextSelection?
        func answers() -> String {
            "accessibility " + (ax.map(String.init(describing:)) ?? "no answer")
                + (browser.safari ? "" : ", page " + (page.map(String.init(describing:)) ?? "no answer"))
        }
        func readUntilSelected() throws -> Bool {
            let deadline = Date().addingTimeInterval(selectionWait)
            while true {
                ax = desktop.focusedTextSelection(pid: pid)
                page = browser.safari ? nil : (try onElement(number, appleSelectionBody, readOnly: "the selection read") as? [Any]).flatMap(pageSelection)
                if (page ?? ax)?.whole == true { return true }
                if Date() >= deadline { return false }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        var notes: [String] = []
        if try !readUntilSelected() {
            guard ax != nil || page != nil else {
                throw BrowserError(.refused, "BrowserHub could not confirm that cmd+a selected the text of element \(number), so it typed nothing (\(answers())).")
            }
            let afterKey = answers()
            let selected = desktop.selectFocusedText(pid: pid)
            if selected { record("selected the field's text by accessibility") }
            guard selected, try readUntilSelected() else {
                throw BrowserError(.refused, "Neither cmd+a nor accessibility selected the whole text of element \(number), so BrowserHub typed nothing (typing would add to the old text; selection as start+length/characters after cmd+a: \(afterKey); after accessibility: \(answers())).")
            }
            notes.append("cmd+a selected nothing (\(afterKey)); accessibility selected the text")
        }
        if ax != nil && page != nil && ax?.whole != page?.whole { notes.append("selection: \(answers())") }
        return notes.isEmpty ? nil : notes.joined(separator: "; ")
    }

    private func pageSelection(_ value: [Any]) -> TextSelection? {
        let n = value.compactMap { ($0 as? NSNumber)?.intValue }
        return n.count == 3 ? TextSelection(location: n[0], length: n[1], characters: n[2]) : nil
    }

    /// Presses a key combination in the front tab with macOS key events. The browser comes forward first when its window
    /// is uncovered at the page's center; otherwise it is refused.
    public func press(_ combination: String) throws -> String {
        try recordingInput("key") {
            let pid = try running()
            try checkPageWindow()
            let page = try viewport()
            let target = try desktop.locate(pid: pid, page: page)
            if try desktop.bringForward(target, at: try target.screenPoint(page)) { record("brought the \(browser.name) window forward") }
            try desktop.key(combination, pid: pid)
            record("pressed \(combination)")
            return "pressed \(combination)"
        }
    }
}
