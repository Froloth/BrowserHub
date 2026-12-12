// The apple_events engine without a browser: its scripts run on a small DOM in JavaScriptCore, the desktop is recorded.
// AppleScript string literals are checked with the real AppleScript compiler (a local `return`, no app is addressed).
import ApplicationServices
import Foundation
import JavaScriptCore
import Testing
@testable import BrowserKit

/// A tab of a form page. `javascript` runs the engine's scripts in JavaScriptCore and records the global names before
/// and after each one, so a script that leaves anything behind fails the test.
private final class FakeBrowser: AppleEventsChannel {
    let js = JSContext()!
    var scripts: [String] = [], javascripts: [String] = []
    var leftovers: [String] = []

    @discardableResult func page(_ script: String) -> Any? {
        let value = js.evaluateScript(script)
        if let error = js.exception { js.exception = nil; Issue.record("page script failed: \(error)") }
        return value?.toObject()
    }
    private func globals() -> Set<String> { Set(page("Object.getOwnPropertyNames(globalThis)") as? [String] ?? []) }

    /// The front window's ID as AppleScript answers it; nil makes the read fail.
    var frontWindow: String? = "711"
    /// The next this many AppleScript calls get no answer (a timeout), and the seconds each one was given.
    var silentScripts = 0, scriptSeconds: [Int] = []
    func script(_ body: String, seconds wait: Int) throws -> String {
        scripts.append(body); scriptSeconds.append(wait)
        if silentScripts > 0 { silentScripts -= 1; throw BrowserError(.timeout, "Browser did not answer in \(wait) seconds.") }
        if body == "id of front window" {
            guard let frontWindow else { throw BrowserError(.browser, "Browser: can't get window 1. (-1719)") }
            return frontWindow
        }
        return ""
    }
    /// The next this many JavaScript calls get no answer (a timeout), and the seconds each call was given.
    var silentCalls = 0, seconds: [Int] = []
    func javascript(_ source: String, seconds wait: Int) throws -> String {
        seconds.append(wait)
        if silentCalls > 0 {
            silentCalls -= 1; javascripts.append(source)
            throw BrowserError(.timeout, "Browser did not answer in \(wait) seconds.")
        }
        javascripts.append(source)
        let before = globals(), value = js.evaluateScript(source)
        if let error = js.exception { js.exception = nil; throw BrowserError(.javascript, "\(error)") }
        leftovers += globals().subtracting(before)
        return value?.toString() ?? ""
    }

    init() {
        page("""
            const window = globalThis, performance = {timeOrigin: 1000.5, getEntries: () => [{entryType: 'navigation', name: location.href, duration: 5, transferSize: 10, responseStatus: 200}]};
            const location = {href: 'https://example.test/form#top'}, innerWidth = 1000, innerHeight = 700, visualViewport = {scale: 1};
            let writes = 0, scrolls = 0, focused = null, hasFocus = true, hit = null;
            class El {
              constructor(tag, props) {
                Object.assign(this, {tagName: tag, type: '', id: '', innerText: '', value: '', title: '', alt: '', placeholder: '', href: '',
                  checked: false, disabled: false, attrs: {}, left: 10, top: 10, width: 100, height: 20, hidden: false, isContentEditable: false}, props);
              }
              getAttribute(k) { return this.attrs[k] ?? null; }
              setAttribute() { writes++; } removeAttribute() { writes++; } focus() { writes++; } click() { writes++; } dispatchEvent() { writes++; }
              matches(s) { return s.split(',').includes(this.tagName.toLowerCase()); }
              getBoundingClientRect() { return {left: this.left, top: this.top, right: this.left + this.width, bottom: this.top + this.height, width: this.width, height: this.height}; }
              checkVisibility() { return !this.hidden; }
              contains(n) { return n === this; }
              scrollIntoView() { scrolls++; this.top = 300; }
            }
            let nodes = [new El('INPUT', {type: 'text', id: 'name', attrs: {name: 'name'}}), new El('BUTTON', {innerText: 'Go', id: 'go', top: 50}),
                         new El('BUTTON', {innerText: 'Covered', id: 'covered', top: 90})];
            const overlay = {tagName: 'SPAN', id: 'overlay', textContent: '', getAttribute: k => k === 'aria-label' ? 'overlay' : null};
            const at = (x, y) => nodes.find(n => { const r = n.getBoundingClientRect(); return !n.hidden && x >= r.left && x < r.right && y >= r.top && y < r.bottom; }) ?? null;
            const document = {title: 'Form', readyState: 'complete', visibilityState: 'visible', body: {innerText: 'Form text'},
              querySelectorAll: () => nodes, get activeElement() { return focused; }, hasFocus: () => hasFocus,
              elementFromPoint: (x, y) => hit ?? at(x, y)};
            const getComputedStyle = el => ({visibility: el.hidden ? 'hidden' : 'visible', display: 'block'});
            void 0;
            """)
    }
}

/// The desktop as BrowserHub sees it: the page's web area at (0, 100) in a 1000×800 window, nothing covering it unless
/// `coveredBy` names a window. Input is recorded and played into the page: a click focuses the element under it.
private final class FakeDesktop: AppleDesktop {
    let tab: FakeBrowser
    var events: [String] = []
    var coveredBy: String?
    var inputSourceIsASCII = true
    /// Whether cmd+a selects the field's text, and whether accessibility reports the selection (else nil).
    var selectAllWorks = true, accessibilityAnswers = true
    /// Accessibility reports a caret after the text whatever the page selected (an accessibility that lags behind).
    var accessibilityShowsCaret = false
    /// cmd+a takes effect only after this many selection reads (a browser that handles the key late).
    var selectAllAfterReads = 0
    /// Whether setting the selection by accessibility works.
    var accessibilitySelects = false
    /// Runs in the page when the pointer arrives (a page that reacts to hover).
    var hover = ""
    var target = ScreenTarget(pid: 42, window: CGRect(x: 0, y: 0, width: 1000, height: 800), windowNumber: 7,
                              webArea: CGRect(x: 0, y: 100, width: 1000, height: 700))
    init(_ tab: FakeBrowser) { self.tab = tab }

    func pid(of bundleID: String) -> pid_t? { 42 }
    func locate(pid: pid_t, page: PageViewport) throws -> ScreenTarget {
        events.append("locate \(page.url)")
        return target
    }
    /// Whether the browser was behind another app, so bringing it forward changes the front app.
    var browserBehind = false
    /// Whether the located window is the browser's main window, and what accessibility says of the window taking keys.
    var mainWindowMatches = true
    var focusedWindowAnswer: Bool? = true
    func isMainWindow(_ target: ScreenTarget) -> Bool { mainWindowMatches }
    func focusedWindowIsTarget(_ target: ScreenTarget) -> Bool? { events.append("ax window check"); return focusedWindowAnswer }
    /// Runs after each click (a browser that changes when the field is clicked).
    var afterClick: () -> Void = {}
    func bringForward(_ target: ScreenTarget, at point: CGPoint) throws -> Bool {
        try checkUncovered(coveredBy.map { ScreenHit(pid: 9, owner: $0, webArea: nil) } ?? ScreenHit(pid: 42, owner: "Browser", webArea: target.webArea), target: target)
        events.append("forward")
        defer { browserBehind = false }
        return browserBehind
    }
    /// The browser leaves the next script after the pointer moves unanswered once.
    weak var silenceAfterMove: FakeBrowser?
    func move(to point: CGPoint) throws {
        events.append("move \(Int(point.x)),\(Int(point.y))"); tab.page(hover)
        if let browser = silenceAfterMove { browser.silentCalls = 1; silenceAfterMove = nil }
    }
    func click(at point: CGPoint, in target: ScreenTarget) throws {
        events.append("click \(Int(point.x)),\(Int(point.y))")
        // A click puts the caret after the text, as in a browser.
        tab.page("focused = at(\(point.x), \(point.y - 100)); if (focused && focused.value !== undefined) focused.selectionStart = focused.selectionEnd = focused.value.length; void 0")
        afterClick()
    }
    func checkTyping(_ text: String) throws { try checkInputSource(asciiCapable: inputSourceIsASCII, name: "2-Set Korean") }
    func key(_ combination: String, pid: pid_t) throws {
        if combination == "Nope" { throw BrowserError(.invalidRequest, "Unknown key Nope.") }
        events.append("key \(combination)")
        if combination == "cmd+a" && selectAllWorks {
            if selectAllAfterReads > 0 { pendingSelectAll = selectAllAfterReads } else { selectAll() }
        }
        if combination == "Backspace" { tab.page("if (focused) focused.value = ''; void 0") }
    }
    func type(_ text: String, pid: pid_t) throws {
        events.append("type \(text)")
        tab.page("focused.value = (focused.selected ? '' : focused.value) + \(jsString(text)); void 0")
    }
    func capture(_ target: ScreenTarget) throws -> String? { "jpeg" }
    private var pendingSelectAll = 0
    private func selectAll() {
        tab.page("if (focused) { focused.selected = true; focused.selectionStart = 0; focused.selectionEnd = focused.value.length; } void 0")
    }
    func selectFocusedText(pid: pid_t) -> Bool {
        events.append("select by accessibility")
        if accessibilitySelects { selectAll() }
        return accessibilitySelects
    }
    func focusedTextSelection(pid: pid_t) -> TextSelection? {
        if pendingSelectAll > 0 { pendingSelectAll -= 1; if pendingSelectAll == 0 { selectAll() } }
        let script = "focused ? [focused.selected ? 0 : focused.value.length, focused.selected ? focused.value.length : 0, focused.value.length].join() : ''"
        guard accessibilityAnswers, let text = tab.page(script) as? String, !text.isEmpty else { return nil }
        let n = text.split(separator: ",").compactMap { Int($0) }
        return accessibilityShowsCaret ? TextSelection(location: n[2], length: 0, characters: n[2]) : TextSelection(location: n[0], length: n[1], characters: n[2])
    }
}

private func engine(safari: Bool = false) -> (AppleEventsEngine, FakeBrowser, FakeDesktop) {
    let tab = FakeBrowser(), desktop = FakeDesktop(tab)
    let browser = AppleBrowser(bundleID: safari ? "com.apple.Safari" : "com.google.Chrome", name: safari ? "Safari" : "Google Chrome")
    return (AppleEventsEngine(browser: browser, channel: tab, desktop: desktop), tab, desktop)
}

private func expectError(_ kind: BrowserError.Kind, containing text: String, _ operation: () throws -> Void) {
    do { try operation(); Issue.record("expected \(kind) containing \(text)") }
    catch let error as BrowserError {
        #expect(error.kind == kind, "\(error.message)")
        #expect(error.message.contains(text), "\(error.message)")
    } catch { Issue.record("unexpected error \(error)") }
}

@Suite struct AppleScriptText {
    /// AppleScript compiles each literal back to the same text.
    @Test func stringLiteralsRoundTripThroughAppleScript() throws {
        let samples = ["plain", "say \"hi\"", #"back\slash \" and \\"#, "line\nbreak\r\ttab", "한글 ✓ 👩‍👩‍👧", "",
                       applePageScript(textLimit: 4000), appleJSWrapper("document.title + \"\\\"\"", expression: true)]
        for sample in samples {
            var error: NSDictionary?
            let result = AppleScriptThread.shared.sync { NSAppleScript(source: "return " + appleScriptString(sample))?.executeAndReturnError(&error) }
            #expect(error == nil, "\(String(describing: error))")
            #expect(result?.stringValue == sample)
        }
    }

    @Test func chromeAndSafariUseTheirOwnTermsForTheFrontTab() throws {
        let (chrome, chromeTab, _) = engine(), (safari, safariTab, _) = engine(safari: true)
        for (e, _) in [(chrome, 0), (safari, 1)] {
            try e.nav("navigate", "https://example.test/\"q\"")
            try e.nav("select_tab", "2.3")
            try e.nav("reload", "")
        }
        #expect(chromeTab.scripts == ["set URL of active tab of front window to \"https://example.test/\\\"q\\\"\"",
                                      "set active tab index of window 2 to 3\nset index of window 2 to 1",
                                      "tell active tab of front window to reload"])
        #expect(safariTab.scripts == ["set URL of current tab of front window to \"https://example.test/\\\"q\\\"\"",
                                      "set current tab of window 2 to tab 3 of window 2\nset index of window 2 to 1",
                                      "set URL of current tab of front window to (URL of current tab of front window)"])
        try chrome.nav("back", "")
        #expect(chromeTab.scripts.last == "tell active tab of front window to go back", "Chrome goes back with its own command")
        expectError(.invalidRequest, containing: "window.tab") { try chrome.nav("close_tab", "3") }
    }

    @Test func browserNamesResolveAndFirefoxIsRefused() throws {
        #expect(try AppleBrowser.resolve(nil).bundleID == "com.google.Chrome")
        #expect(try AppleBrowser.resolve("Safari").safari)
        #expect(try AppleBrowser.resolve("com.apple.SafariTechnologyPreview").safari)
        #expect(try !AppleBrowser.resolve("brave").safari)
        expectError(.unsupported, containing: "Firefox") { _ = try AppleBrowser.resolve("org.mozilla.firefox") }
    }
}

@Suite struct JavaScriptSetting {
    let chrome = AppleBrowser(bundleID: "com.google.Chrome", name: "Google Chrome")
    let safari = AppleBrowser(bundleID: "com.apple.Safari", name: "Safari")

    /// The text Chrome 14x gave in a Korean session for a Guest window, where the setting starts off (2026-12-12).
    @Test func chromesLocalizedRefusalIsTheSettingWithItsMenu() {
        let message = "Google Chrome got an error: AppleScript를 통한 자바스크립트 실행 기능이 꺼져 있습니다. 이 기능을 사용하도록 설정하려면 메뉴 바에서 보기 > 개발자 > Apple Events의 자바스크립트 허용으로 이동하세요."
        let error = appleEventsError(number: 12, message: message, browser: chrome, javascript: true)
        #expect(error.kind == .unsupported)
        #expect(error.message.contains("View > Developer > Allow JavaScript from Apple Events"))
        #expect(error.message.contains("Ask the user first"))
    }
    @Test func safarisRefusalNamesTheDevelopMenu() {
        let error = appleEventsError(number: 8, message: "You must enable the 'Allow JavaScript from Apple Events' option in Safari's Develop menu to use 'do JavaScript'.",
                                     browser: safari, javascript: true)
        #expect(error.kind == .unsupported)
        #expect(error.message.contains("Develop > Allow JavaScript from Apple Events"))
    }
    @Test func otherErrorsAreNotTheSetting() {
        #expect(appleEventsError(number: 12, message: "x", browser: chrome, javascript: false).kind == .browser, "tab commands never mean the setting")
        #expect(appleEventsError(number: -1743, message: "Not authorized", browser: chrome, javascript: true).kind == .refused)
        #expect(appleEventsError(number: -1712, message: "timed out", browser: safari, javascript: true).kind == .timeout)
        #expect(appleEventsError(number: -1728, message: "Can't get window 1.", browser: safari, javascript: true).kind == .missingTab)
    }
    @Test func tabsStillWorkAndThePageIsRefusedWithTheGuidance() throws {
        final class Off: AppleEventsChannel {
            func script(_ body: String, seconds: Int) throws -> String { "1.1\ttrue\tGuest\tfile:///x\n" }
            func javascript(_ source: String, seconds: Int) throws -> String {
                throw appleEventsError(number: 12, message: "자바스크립트 실행 기능이 꺼져 있습니다", browser: AppleBrowser(bundleID: "com.google.Chrome", name: "Google Chrome"), javascript: true)
            }
        }
        let tab = FakeBrowser()
        let e = AppleEventsEngine(browser: chrome, channel: Off(), desktop: FakeDesktop(tab))
        #expect(try e.tabs() == "Tabs (window.tab, * = shown in its window; window 1 is the front window):\n1.1 * Guest — file:///x")
        expectError(.unsupported, containing: "View > Developer") { _ = try e.pageData(textLimit: 4000) }
    }
}

@Suite struct ElementNumbers {
    @Test func elementsKeepTheirNumbersWhenOthersAreAddedOrValuesChange() {
        var numbers = DocumentNumbers()
        #expect(numbers.number([(0, "name"), (1, "go"), (2, "covered")], truncated: false) == [0, 1, 2])
        // A banner arrives first and the go button leaves; the field's value is not part of its key.
        #expect(numbers.number([(0, "banner"), (1, "name"), (3, "covered")], truncated: false) == [3, 0, 2])
        #expect(numbers.refs[0] == ElementRef(index: 1, key: "name", unique: true))
        #expect(numbers.refs[1] == nil, "an element that is gone loses its number")
        #expect(numbers.number([(0, "go")], truncated: false) == [4], "numbers are not reused in a document")
    }
    @Test func sameKeysAreTakenInDOMOrderAndAreNotUnique() {
        var numbers = DocumentNumbers()
        #expect(numbers.number([(0, "row"), (1, "row"), (2, "row")], truncated: false) == [0, 1, 2])
        #expect(numbers.number([(0, "row"), (1, "row")], truncated: false) == [0, 1])
        #expect(numbers.refs.values.allSatisfy { !$0.unique })
    }
    @Test func aCutReadHasNoUniqueKeys() {
        var numbers = DocumentNumbers()
        _ = numbers.number([(0, "a")], truncated: true)
        #expect(numbers.refs[0]?.unique == false, "elements beyond the cut may share the key")
    }
    @Test func documentsAreKeptApart() {
        var pages = PageNumbers()
        _ = pages.number(document: "1", [(0, "a")], truncated: false)
        _ = pages.number(document: "2", [(5, "b")], truncated: false)
        #expect(pages.refs(0) == ["1": ElementRef(index: 0, key: "a", unique: true), "2": ElementRef(index: 5, key: "b", unique: true)])
    }
}

@Suite struct FindingElementsAgain {
    private func readAndClick(_ change: String) throws -> (FakeDesktop, Result<String, BrowserError>) {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        tab.page(change)
        do { return (desktop, .success(try e.click(1))) } catch let error as BrowserError { return (desktop, .failure(error)) }
    }

    @Test func theSameElementAtItsIndexIsClicked() throws {
        let (desktop, result) = try readAndClick("void 0")
        #expect(try result.get() == "clicked at (60, 60)")
        #expect(desktop.events == ["locate https://example.test/form", "forward", "move 60,160", "click 60,160"])
    }
    @Test func aUniqueElementThatMovedInTheDOMIsFoundByItsKey() throws {
        let (desktop, result) = try readAndClick("nodes.unshift(new El('A', {innerText: 'News', href: 'https://example.test/n', attrs: {href: '/n'}, top: 200})); void 0")
        #expect(try result.get() == "clicked at (60, 60)")
        #expect(desktop.events.last == "click 60,160")
    }
    @Test func anElementWhoseKeyChangedIsRefusedBeforeInput() throws {
        let (desktop, result) = try readAndClick("nodes[1].innerText = 'Delete'; void 0")
        #expect(throws: BrowserError.self) { try result.get() }
        if case .failure(let error) = result { #expect(error.message.contains("Element 1 changed")) }
        #expect(desktop.events.isEmpty)
    }
    @Test func aRepeatedKeyIsNotGuessedAfterTheDOMMoved() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes.push(new El('BUTTON', {innerText: 'Go', id: 'go', top: 130})); void 0")
        _ = try e.pageData(textLimit: 100)
        tab.page("nodes.unshift(new El('BUTTON', {innerText: 'New', top: 200})); void 0")
        expectError(.refused, containing: "Element 1 changed") { _ = try e.click(1) }
        #expect(desktop.events.isEmpty)
    }
    @Test func anotherDocumentHasNoElementsYet() throws {
        let (desktop, result) = try readAndClick("performance.timeOrigin = 2000.25; void 0")
        if case .failure(let error) = result { #expect(error.message.contains("No element 1 in this page")) } else { Issue.record("clicked") }
        #expect(desktop.events.isEmpty)
    }
}

@Suite struct AppleEventsInput {
    @Test func pageLinesAreNumberedByBrowserHub() throws {
        let (e, _, _) = engine()
        let page = try e.pageData(textLimit: 100)
        #expect(page["elements"] as? [String] == ["0 input[text]", "1 button \"Go\"", "2 button \"Covered\""])
        #expect(page["documentID"] as? String == "1000.5")
        #expect(page["textHash"] != nil && page["items"] == nil)
    }

    @Test func pageCoveredElementIsRefusedBeforeInput() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        tab.page("hit = overlay; void 0")
        expectError(.refused, containing: "covered by span#overlay \"overlay\"") { _ = try e.click(2) }
        #expect(desktop.events.isEmpty)
    }
    @Test func aWindowCoveringTheBrowserIsRefusedBeforeInput() throws {
        let (e, _, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        desktop.coveredBy = "Terminal"
        expectError(.refused, containing: "Another window (Terminal) covers the browser") { _ = try e.click(1) }
        #expect(desktop.events == ["locate https://example.test/form"])
    }
    @Test func aHiddenTabIsRefused() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        tab.page("document.visibilityState = 'hidden'; void 0")
        expectError(.refused, containing: "not shown") { _ = try e.click(1) }
        #expect(desktop.events.isEmpty)
    }
    @Test func anElementThatMovesOnHoverIsNotClicked() throws {
        let (e, _, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        desktop.hover = "nodes[1].top = 52; void 0"
        expectError(.refused, containing: "moved when the pointer reached it") { _ = try e.click(1) }
        #expect(desktop.events.last == "move 60,160", "only the pointer moved")
    }
    @Test func aWideDocumentTakesClicksAndTextInItsScrollArea() throws {
        let (e, tab, desktop) = engine(safari: true)
        // The web area is the document, 3000 wide and scrolled 500 sideways; the scroll area shows the 1000×700 viewport.
        desktop.target = ScreenTarget(pid: 42, window: CGRect(x: 0, y: 0, width: 1000, height: 800), windowNumber: 7,
                                      webArea: CGRect(x: -500, y: 100, width: 3000, height: 683), viewport: CGRect(x: 0, y: 100, width: 1000, height: 700))
        _ = try e.pageData(textLimit: 100)
        #expect(try e.click(1) == "clicked at (60, 60)")
        #expect(desktop.events.suffix(2) == ["move 60,160", "click 60,160"])
        #expect(try e.fill(0, "Ada") == "filled")
        #expect(tab.page("nodes[0].value") as? String == "Ada")
    }
    @Test func aPointOnTheScrollBarIsNotTheElement() throws {
        let (e, tab, desktop) = engine(safari: true)
        // A horizontal scroll bar takes the bottom 17 of the 700 high viewport; the element's center is on it.
        tab.page("visualViewport.width = 1000; visualViewport.height = 683; nodes[1].top = 675; void 0")
        _ = try e.pageData(textLimit: 100)
        expectError(.refused, containing: "outside the viewport") { _ = try e.click(1) }
        #expect(!desktop.events.contains { $0.hasPrefix("move") || $0.hasPrefix("click") })
    }
    @Test func anElementOutsideTheViewportIsScrolledInFirst() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes[2].top = 900; void 0")
        _ = try e.pageData(textLimit: 100)
        #expect(try e.click(2) == "clicked at (60, 310)")
        #expect(tab.page("scrolls") as? Int == 1)
        #expect(desktop.events.last == "click 60,410")
    }

    @Test func fillClicksSelectsAllAndTypesWithKeyEvents() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes[0].value = 'old'; void 0")
        _ = try e.pageData(textLimit: 100)
        #expect(try e.fill(0, "Ada Lovelace") == "filled")
        #expect(desktop.events == ["locate https://example.test/form", "forward", "move 60,120", "click 60,120", "ax window check", "key cmd+a", "type Ada Lovelace"])
        #expect(tab.page("nodes[0].value") as? String == "Ada Lovelace")
        #expect(tab.page("writes") as? Int == 0, "no script focus, click, attribute or event")
    }
    @Test func emptyTextIsDeletedWithBackspace() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes[0].value = 'old'; void 0")
        _ = try e.pageData(textLimit: 100)
        #expect(try e.fill(0, "") == "filled")
        #expect(desktop.events.suffix(2) == ["key cmd+a", "key Backspace"])
    }
    @Test func textThatCmdAFailedToSelectIsNotAddedTo() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes[0].value = 'old'; void 0")
        _ = try e.pageData(textLimit: 100)
        desktop.selectAllWorks = false
        expectError(.refused, containing: "Neither cmd+a nor accessibility selected the whole text") { _ = try e.fill(0, "new") }
        #expect(desktop.events.suffix(2) == ["key cmd+a", "select by accessibility"], "nothing typed after the failed selection")
        #expect(tab.page("nodes[0].value") as? String == "old")
    }
    @Test func withoutAccessibilityChromeReadsTheSelectionInItsIsolatedWorldAndSafariRefuses() throws {
        let (chrome, chromeTab, chromeDesktop) = engine()
        chromeTab.page("nodes[0].value = 'old'; void 0")
        _ = try chrome.pageData(textLimit: 100)
        chromeDesktop.accessibilityAnswers = false
        #expect(try chrome.fill(0, "new") == "filled")
        let (safari, safariTab, safariDesktop) = engine(safari: true)
        safariTab.page("nodes[0].value = 'old'; void 0")
        _ = try safari.pageData(textLimit: 100)
        safariDesktop.accessibilityAnswers = false
        expectError(.refused, containing: "could not confirm") { _ = try safari.fill(0, "new") }
        #expect(!safariDesktop.events.contains { $0.hasPrefix("type") })
    }
    @Test func whenCmdADoesNotSelectAccessibilitySelectsTheTextAndTheResultSaysSo() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes[0].value = 'old'; void 0")
        _ = try e.pageData(textLimit: 100)
        desktop.selectAllWorks = false
        desktop.accessibilitySelects = true
        #expect(try e.fill(0, "new") == "filled (cmd+a selected nothing (accessibility 3+0/3, page 3+0/3); accessibility selected the text)")
        #expect(tab.page("nodes[0].value") as? String == "new")
        #expect(desktop.events.suffix(3) == ["key cmd+a", "select by accessibility", "type new"])
    }
    @Test func aSelectionThatArrivesLateIsReadAgain() throws {
        let (e, tab, desktop) = engine(safari: true)
        tab.page("nodes[0].value = 'old'; void 0")
        _ = try e.pageData(textLimit: 100)
        desktop.selectAllAfterReads = 3
        #expect(try e.fill(0, "new") == "filled")
        #expect(tab.page("nodes[0].value") as? String == "new")
    }
    @Test func chromeNamesBothSelectionAnswersWhenTheyDisagreeOrRefuses() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes[0].value = 'old'; void 0")
        _ = try e.pageData(textLimit: 100)
        desktop.accessibilityShowsCaret = true
        #expect(try e.fill(0, "new") == "filled (selection: accessibility 3+0/3, page 0+3/3)")
        let (refusing, refusingTab, refusingDesktop) = engine()
        refusingTab.page("nodes[0].value = 'old'; void 0")
        _ = try refusing.pageData(textLimit: 100)
        refusingDesktop.selectAllWorks = false
        expectError(.refused, containing: "after cmd+a: accessibility 3+0/3, page 3+0/3; after accessibility: ") { _ = try refusing.fill(0, "new") }
    }

    @Test func fillRefusalsComeBeforeAnyInput() throws {
        let (e, tab, desktop) = engine()
        tab.page("nodes.push(new El('SELECT', {top: 130, selectedOptions: []})); void 0")
        _ = try e.pageData(textLimit: 100)
        expectError(.unsupported, containing: "select menu") { _ = try e.fill(3, "x") }
        expectError(.invalidRequest, containing: "not a text field") { _ = try e.fill(1, "x") }
        expectError(.invalidRequest, containing: "one-line field") { _ = try e.fill(0, "a\nb") }
        desktop.inputSourceIsASCII = false
        expectError(.refused, containing: "2-Set Korean") { _ = try e.fill(0, "x") }
        #expect(desktop.events.isEmpty)
    }
    @Test func typingWaitsForTheFocus() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        tab.page("hasFocus = false; void 0")
        expectError(.refused, containing: "did not take the keyboard focus") { _ = try e.fill(0, "x") }
        #expect(!desktop.events.contains { $0.hasPrefix("key") || $0.hasPrefix("type") })
    }

    @Test func screenPointsFollowThePageZoom() throws {
        let target = ScreenTarget(pid: 1, window: CGRect(x: 0, y: 30, width: 1000, height: 830), windowNumber: 1,
                                  webArea: CGRect(x: 0, y: 130, width: 1000, height: 730))
        #expect(try target.screenPoint(PageViewport(x: 10, y: 20, width: 1000, height: 730, url: "", document: "")) == CGPoint(x: 10, y: 150))
        #expect(try target.screenPoint(PageViewport(x: 10, y: 20, width: 800, height: 584, url: "", document: "")) == CGPoint(x: 12.5, y: 155))
        expectError(.refused, containing: "does not match") { _ = try target.screenPoint(PageViewport(x: 10, y: 20, width: 1000, height: 600, url: "", document: "")) }
        expectError(.refused, containing: "pinch") { _ = try target.screenPoint(PageViewport(x: 10, y: 20, width: 1000, height: 730, scale: 1.5, url: "", document: "")) }
    }
    /// Safari's web area of a document wider than the window takes the document's size (live-22: 3634×731 in a
    /// 1100×748 view). Its scroll area shows the viewport, here scrolled 500 points sideways.
    @Test func aWideDocumentIsPlacedByItsScrollArea() throws {
        let window = CGRect(x: 80, y: 80, width: 1100, height: 800), scrollArea = CGRect(x: 80, y: 132, width: 1100, height: 748)
        let wide = CGRect(x: -420, y: 132, width: 3634, height: 731)
        let page = PageViewport(x: 40, y: 20, width: 1100, height: 748, url: "", document: "")
        let viewport = try #require(viewportOnScreen(page, webArea: wide, scrollArea: scrollArea, window: window))
        #expect(viewport == scrollArea)
        // getBoundingClientRect is relative to the viewport, whatever scrollX is: the point is 40 from the left edge of what shows.
        let target = ScreenTarget(pid: 1, window: window, windowNumber: 1, webArea: wide, viewport: viewport)
        #expect(try target.screenPoint(page) == CGPoint(x: 120, y: 152))
        // The hit test still finds the wide web area there, which is the target's page.
        try checkUncovered(ScreenHit(pid: 1, owner: "Safari", webArea: wide), target: target)
        // A web area that fits is used as before, scroll area or not.
        let fitting = CGRect(x: 80, y: 132, width: 1100, height: 748)
        #expect(viewportOnScreen(page, webArea: fitting, scrollArea: nil, window: window) == fitting)
    }
    @Test func aWideDocumentIsRefusedUnlessItsScrollAreaFitsInsideTheWindow() {
        let window = CGRect(x: 80, y: 80, width: 1100, height: 800), wide = CGRect(x: 80, y: 132, width: 3634, height: 731)
        let page = PageViewport(x: 40, y: 20, width: 1100, height: 748, url: "", document: "")
        #expect(viewportOnScreen(page, webArea: wide, scrollArea: nil, window: window) == nil, "no scroll area")
        #expect(viewportOnScreen(page, webArea: wide, scrollArea: CGRect(x: 80, y: 132, width: 1100, height: 600), window: window) == nil,
                "a scroll area that does not fit the viewport")
        #expect(viewportOnScreen(page, webArea: wide, scrollArea: CGRect(x: 80, y: 200, width: 1100, height: 748), window: window) == nil,
                "a scroll area that reaches out of the window")
        #expect(viewportOnScreen(page, webArea: wide, scrollArea: CGRect(x: -200, y: 132, width: 1100, height: 748), window: window) == nil,
                "a scroll area left of the window")
    }
    @Test func onlyThePageOfTheTargetTakesInput() throws {
        let target = ScreenTarget(pid: 1, window: CGRect(x: 0, y: 0, width: 500, height: 500), windowNumber: 3, webArea: CGRect(x: 0, y: 50, width: 500, height: 450))
        try checkUncovered(ScreenHit(pid: 1, owner: "Chrome", webArea: CGRect(x: 0, y: 50.2, width: 500, height: 450)), target: target)
        expectError(.refused, containing: "(Notes) covers") { try checkUncovered(ScreenHit(pid: 3, owner: "Notes", webArea: nil), target: target) }
        expectError(.refused, containing: "Part of the browser") { try checkUncovered(ScreenHit(pid: 1, owner: "Chrome", webArea: nil), target: target) }
        expectError(.refused, containing: "Part of the browser") {
            try checkUncovered(ScreenHit(pid: 1, owner: "Chrome", webArea: CGRect(x: 600, y: 50, width: 500, height: 450)), target: target)
        }
        expectError(.refused, containing: "Nothing on screen") { try checkUncovered(nil, target: target) }
    }
    @Test func everyAppleScriptRunsOnOneThreadWithARunLoop() throws {
        let threads = (0..<4).map { _ in
            DispatchQueue.global().sync { AppleScriptThread.shared.sync { (Thread.current, CFRunLoopGetCurrent() === CFRunLoopGetCurrent()) } }
        }
        #expect(threads.allSatisfy { $0.0 === AppleScriptThread.shared && $0.1 })
        #expect(!Thread.isMainThread || threads.allSatisfy { $0.0 !== Thread.main })
        var error: NSDictionary?
        let answer = AppleScriptThread.shared.sync { NSAppleScript(source: "return \"a\" & \"b\"")?.executeAndReturnError(&error).stringValue }
        #expect(answer == "ab" && error == nil)
    }
    @Test func aReadThatGetsNoAnswerIsSentOnceMoreAndTold() throws {
        let (e, tab, _) = engine()
        tab.silentCalls = 1
        let page = try e.pageData(textLimit: 100)
        #expect(page.str("documentID") != nil)
        #expect(tab.javascripts.count == 2 && tab.javascripts[0] == tab.javascripts[1], "the same page read, sent twice")
        #expect(tab.seconds == [5, 5])
        #expect(e.takeRetryNote()?.contains("did not answer the page read in 5 seconds; BrowserHub asked once more") == true)
        #expect(e.takeRetryNote() == nil, "the note is told once")
    }
    @Test func aReadThatGetsNoAnswerTwiceIsTheError() throws {
        let (e, tab, _) = engine()
        tab.silentCalls = 2
        expectError(.timeout, containing: "did not answer the page read in 5 seconds, nor when BrowserHub asked once more") { _ = try e.pageData(textLimit: 100) }
        #expect(tab.javascripts.count == 2)
    }
    @Test func inputJsAndStateChangesAreNeverSentAgain() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        // The js action: the caller's code.
        tab.javascripts = []; tab.silentCalls = 1
        expectError(.timeout, containing: "did not answer") { _ = try e.runJS("1 + 1") }
        #expect(tab.javascripts.count == 1)
        // Safari's back runs history.back(), which changes the page.
        let (safari, safariTab, _) = engine(safari: true)
        safariTab.silentCalls = 1
        expectError(.timeout, containing: "did not answer") { try safari.nav("back", "") }
        #expect(safariTab.javascripts.count == 1)
        // click: the first hit test may scroll, so it is not sent again; no input goes out.
        tab.javascripts = []; tab.silentCalls = 1; desktop.events = []
        expectError(.timeout, containing: "did not answer") { _ = try e.click(2) }
        #expect(tab.javascripts.count == 1 && !desktop.events.contains { $0.hasPrefix("click") })
        // The hit test after the pointer moved only reads: sent again, and then exactly one click.
        tab.javascripts = []; desktop.events = []
        desktop.silenceAfterMove = tab
        #expect(try e.click(2).hasPrefix("clicked at"))
        #expect(desktop.events.filter { $0.hasPrefix("click") }.count == 1)
        #expect(e.takeRetryNote()?.contains("the hit test of element 2") == true)
    }

    @Test func theFrontWindowsIDIsReadOnceMoreAndStillRefusedWhenItStaysSilent() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        _ = e.takeRetryNote()
        tab.silentScripts = 1; tab.scriptSeconds = []
        #expect(try e.click(2).hasPrefix("clicked at"))
        #expect(tab.scriptSeconds.prefix(2) == [5, 5], "5 seconds, asked once more")
        #expect(e.takeRetryNote()?.contains("did not answer the front window's ID in 5 seconds; BrowserHub asked once more") == true)
        desktop.events = []; tab.silentScripts = 2
        expectError(.refused, containing: "could not read which Google Chrome window is in front (Google Chrome did not answer the front window's ID in 5 seconds, nor when BrowserHub asked once more), so it sent no input") { _ = try e.click(2) }
        #expect(desktop.events.isEmpty, "not let through")
    }
    @Test func theTabListIsReadOnceMore() throws {
        let (e, tab, _) = engine()
        tab.silentScripts = 1
        _ = try e.tabs()
        #expect(tab.scripts.count == 2 && tab.scripts[0] == tab.scripts[1] && tab.scriptSeconds == [5, 5])
        #expect(e.takeRetryNote()?.contains("the tab list") == true)
        // Opening, navigating and selecting change the browser: never sent again.
        tab.scripts = []; tab.silentScripts = 1
        expectError(.timeout, containing: "did not answer") { try e.nav("select_tab", "1.1") }
        #expect(tab.scripts.count == 1)
    }

    @Test func fillThatStopsAfterTheClickSaysTheClickWentOut() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        desktop.focusedWindowAnswer = nil  // accessibility cannot tell, so the browser is asked
        desktop.afterClick = { tab.frontWindow = nil }  // live-24: the window ID read before cmd+a got no answer
        do { _ = try e.fill(0, "Ada"); Issue.record("expected a refusal") }
        catch let error as BrowserError {
            #expect(error.message.hasPrefix("BrowserHub could not read which Google Chrome window is in front, so it sent no more input."))
            #expect(error.message.hasSuffix("Already sent in this fill: moved the pointer to element 0, clicked element 0; it typed nothing."))
            #expect(error.sent == ["moved the pointer to element 0", "clicked element 0"])
            #expect(errorInfo(error)["effect"] as? String == "partial" && errorInfo(error)["sent"] as? [String] == error.sent)
        }
        #expect(!desktop.events.contains { $0.hasPrefix("key") || $0.hasPrefix("type") })
    }
    @Test func fillChecksTheWindowAfterItsClickByAccessibility() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        var askedAfterClick = 0
        desktop.afterClick = { tab.scripts = [] }
        #expect(try e.fill(0, "Ada") == "filled")
        askedAfterClick = tab.scripts.filter { $0 == "id of front window" }.count
        #expect(askedAfterClick == 0, "the browser is not asked while it handles the click")
        #expect(desktop.events.contains("ax window check"))
    }
    @Test func anotherWindowTakingKeysAfterTheClickIsRefusedBeforeAnyKey() throws {
        let (e, _, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        desktop.focusedWindowAnswer = false
        do { _ = try e.fill(0, "Ada"); Issue.record("expected a refusal") }
        catch let error as BrowserError {
            #expect(error.message.hasPrefix("The window that takes keys is not the Google Chrome window whose page BrowserHub read, so it sent no more input."))
            #expect(error.sent == ["moved the pointer to element 0", "clicked element 0"])
        }
        #expect(!desktop.events.contains { $0.hasPrefix("key") || $0.hasPrefix("type") })
    }
    @Test func theBrowserIsAskedWhenAccessibilityCannotTellOrTheWindowWasNotPinned() throws {
        for (pinned, answer) in [(true, nil), (false, true)] as [(Bool, Bool?)] {
            let (e, tab, desktop) = engine()
            _ = try e.pageData(textLimit: 100)
            desktop.mainWindowMatches = pinned; desktop.focusedWindowAnswer = answer
            desktop.afterClick = { tab.scripts = [] }
            #expect(try e.fill(0, "Ada") == "filled (window checked with Google Chrome after the click)")
            #expect(tab.scripts.contains("id of front window"))
            // And when the browser then does not answer, it is refused, never let through.
            desktop.afterClick = { tab.frontWindow = nil }
            expectError(.refused, containing: "could not read which Google Chrome window is in front") { _ = try e.fill(0, "Bob") }
            tab.frontWindow = "711"
        }
    }
    @Test func theWindowTakingKeysIsTheTargetOnlyByItsOwnElementAndNumber() {
        let mine = AXUIElementCreateApplication(42), other = AXUIElementCreateApplication(43)
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = ScreenTarget(pid: 42, window: frame, windowNumber: 7, webArea: frame, axWindow: mine)
        #expect(focusedWindowIsTarget(frontPID: 42, focused: mine, numbersWithFrame: [7], target: target) == true)
        #expect(focusedWindowIsTarget(frontPID: 9, focused: mine, numbersWithFrame: [7], target: target) == false, "another app")
        #expect(focusedWindowIsTarget(frontPID: 42, focused: other, numbersWithFrame: [7], target: target) == false, "another window, same frame")
        #expect(focusedWindowIsTarget(frontPID: 42, focused: mine, numbersWithFrame: [8], target: target) == false, "another window number")
        #expect(focusedWindowIsTarget(frontPID: 42, focused: mine, numbersWithFrame: [], target: target) == false, "moved or gone")
        #expect(focusedWindowIsTarget(frontPID: 42, focused: mine, numbersWithFrame: [7, 8], target: target) == nil, "two windows with this frame")
        #expect(focusedWindowIsTarget(frontPID: 42, focused: nil, numbersWithFrame: [7], target: target) == nil)
        #expect(focusedWindowIsTarget(frontPID: nil, focused: mine, numbersWithFrame: [7], target: target) == nil)
        let unpinned = ScreenTarget(pid: 42, window: frame, windowNumber: 7, webArea: frame)
        #expect(focusedWindowIsTarget(frontPID: 42, focused: mine, numbersWithFrame: [7], target: unpinned) == nil)
    }
    @Test func clickThatStopsAfterThePointerMovedSaysSo() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        desktop.browserBehind = true
        desktop.hover = "nodes[1].top = 400; void 0"  // the element moves when the pointer arrives
        do { _ = try e.click(1); Issue.record("expected a refusal") }
        catch let error as BrowserError {
            #expect(error.message.hasSuffix("Already sent in this click: brought the Google Chrome window forward, moved the pointer to element 1; it did not click."))
            #expect(error.sent == ["brought the Google Chrome window forward", "moved the pointer to element 1"])
        }
        #expect(!desktop.events.contains { $0.hasPrefix("click") })
        _ = tab
    }
    @Test func keyThatStopsAfterTheBrowserCameForwardSaysSo() throws {
        let (e, _, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        desktop.browserBehind = true
        do { _ = try e.press("Nope"); Issue.record("expected an error") }
        catch let error as BrowserError {
            #expect(error.message == "Unknown key Nope. Already sent in this key: brought the Google Chrome window forward; it pressed no key.")
            #expect(errorInfo(error)["effect"] as? String == "partial")
        }
    }
    @Test func aRefusalBeforeAnyInputStaysRefused() throws {
        let (e, _, _) = engine()
        do { _ = try e.press("Enter"); Issue.record("expected a refusal") }
        catch let error as BrowserError {
            #expect(error.sent.isEmpty && error.message.contains("sent no input") && !error.message.contains("Already sent"))
            #expect(errorInfo(error)["effect"] as? String == "refused" && errorInfo(error)["sent"] == nil)
        }
    }

    @Test func elementActionsGoOnlyToTheWindowWhosePageWasRead() throws {
        let (e, tab, desktop) = engine()
        _ = try e.pageData(textLimit: 100)
        #expect(try e.click(2).hasPrefix("clicked at"), "the same window")
        tab.frontWindow = "999"; desktop.events = []
        for action in [{ _ = try e.click(2) }, { _ = try e.fill(0, "x") }, { _ = try e.press("Enter") }] as [() throws -> Void] {
            expectError(.refused, containing: "not the one whose page BrowserHub read, so it sent no input. Read the page again") { try action() }
        }
        #expect(desktop.events.isEmpty, "no input to another window")
        tab.frontWindow = nil
        expectError(.refused, containing: "could not read which Google Chrome window is in front, so it sent no input") { _ = try e.click(2) }
        #expect(desktop.events.isEmpty)
        // A page read whose window ID could not be read refuses too, even when the ID reads later.
        _ = try e.pageData(textLimit: 100)
        tab.frontWindow = "711"
        expectError(.refused, containing: "could not read which") { _ = try e.click(2) }
        #expect(desktop.events.isEmpty)
        // Reading the page again in the new front window is the way back.
        tab.frontWindow = "999"
        _ = try e.pageData(textLimit: 100)
        #expect(try e.click(2).hasPrefix("clicked at"))
    }
    @Test func keyNeedsAPageReadFirst() throws {
        let (e, _, desktop) = engine()
        expectError(.refused, containing: "has not read a page in Google Chrome yet, so it does not know which window the input would go to and sent no input. Read the page first") { _ = try e.press("Enter") }
        #expect(desktop.events.isEmpty)
        _ = try e.pageData(textLimit: 100)
        #expect(try e.press("Enter") == "pressed Enter")
        #expect(desktop.events.contains("key Enter"))
    }

    @Test func modifiersAreFlagsChangedEventsHeldAcrossTheKey() throws {
        #expect(keyEvents(try KeyStroke("cmd+a")) == [
            KeyEvent(type: .flagsChanged, code: 55, flags: .maskCommand), KeyEvent(type: .keyDown, code: 0, flags: .maskCommand),
            KeyEvent(type: .keyUp, code: 0, flags: .maskCommand), KeyEvent(type: .flagsChanged, code: 55, flags: []),
        ])
        #expect(keyEvents(try KeyStroke("cmd+shift+z")).map(\.flags) == [
            .maskCommand, [.maskCommand, .maskShift], [.maskCommand, .maskShift], [.maskCommand, .maskShift], .maskCommand, [],
        ])
        #expect(keyEvents(try KeyStroke("Enter")) == [KeyEvent(type: .keyDown, code: 36, flags: []), KeyEvent(type: .keyUp, code: 36, flags: [])])
        #expect(keyEvents(KeyStroke(character: "A")!).map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
    }
    @Test func theWholeTextIsSelectedOnlyFromStartToEnd() {
        #expect(wholeTextSelected(location: 0, length: 12, characters: 12))
        #expect(wholeTextSelected(location: 0, length: 0, characters: 0))
        #expect(!wholeTextSelected(location: 12, length: 0, characters: 12), "a caret after the text")
        #expect(!wholeTextSelected(location: 2, length: 10, characters: 12))
    }

    @Test func keyCombinationsBecomeUSKeysWithModifiers() throws {
        #expect(try KeyStroke("cmd+a") == KeyStroke(modifiers: [55], flags: .maskCommand, code: 0, text: nil), "no text with cmd: the key code makes the shortcut")
        #expect(try KeyStroke("Enter") == KeyStroke(modifiers: [], flags: [], code: 36, text: nil))
        #expect(try KeyStroke("shift+Tab").modifiers == [56])
        #expect(try KeyStroke("ArrowDown").code == 125)
        #expect(KeyStroke(character: "A") == KeyStroke(modifiers: [56], flags: .maskShift, code: 0, text: "A"))
        #expect(KeyStroke(character: "!") == KeyStroke(modifiers: [56], flags: .maskShift, code: 18, text: "!"))
        #expect(KeyStroke(character: "안") == KeyStroke(modifiers: [], flags: [], code: 0, text: "안"))
        #expect(throws: BrowserError.self) { try KeyStroke("hyper+a") }
    }
}

@Suite struct NothingLeftInThePage {
    /// Every script the engine sends, after a page read, clicks, fills and js calls, ran without adding a global and
    /// without calling setAttribute, focus, click or dispatchEvent on an element.
    @Test func scriptsLeaveNoGlobalsAttributesOrScriptedEvents() throws {
        let (e, tab, _) = engine(safari: true)
        _ = try e.pageData(textLimit: 100)
        _ = try e.click(1)
        _ = try e.fill(0, "x")
        _ = try e.evaluate("document.title")
        _ = try e.network(filter: nil, limit: 5)
        #expect(tab.leftovers.isEmpty, "\(tab.leftovers)")
        #expect(tab.page("writes") as? Int == 0)
        for script in tab.javascripts {
            for pattern in [#"(window|globalThis|self)\s*\.\s*[\w$]+\s*="#, #"setAttribute|removeAttribute|dispatchEvent|\.click\(|\.focus\(|console\.|\beval\("#, "data-mcu", "__mcu", "__bh"] {
                #expect(script.range(of: pattern, options: .regularExpression) == nil, "\(pattern) in \(script.prefix(120))")
            }
        }
    }

    @Test func jsIsStrictAndGlobalsItAddsAreAnErrorAndRemoved() throws {
        let (e, tab, _) = engine(safari: true)
        #expect(try e.evaluate("document.title") as? String == "Form")
        #expect(try e.evaluate("const n = 2;\nreturn n * 2") as? Int == 4)
        expectError(.javascript, containing: "ReferenceError") { _ = try e.evaluate("undeclared = 5") }
        #expect(tab.page("typeof undeclared") as? String == "undefined", "strict mode made no global")
        expectError(.javascript, containing: "added leak") { _ = try e.evaluate("window.leak = 1") }
        #expect(tab.page("typeof leak") as? String == "undefined", "BrowserHub removed it")
        let sent = tab.javascripts.count
        expectError(.invalidRequest, containing: "not JavaScript") { _ = try e.evaluate("let x = ") }
        #expect(tab.javascripts.count == sent, "code that does not parse is not sent")
        #expect(try jsCodeIsExpression("document.querySelectorAll('a').length"))
        #expect(try !jsCodeIsExpression("for (const a of []) {}\nreturn 1"))
    }

    @Test func safariRefusesTheJSActionBeforeAnythingRunsButKeepsItsOwnReads() throws {
        let (safari, tab, _) = engine(safari: true)
        expectError(.refused, containing: "main world") { _ = try safari.runJS("document.title") }
        #expect(tab.javascripts.isEmpty, "nothing ran in the page")
        #expect(try safari.cookies().hasPrefix("Cookies that the page can read"))
        #expect(tab.leftovers.isEmpty)
        let (chrome, _, _) = engine()
        #expect(try chrome.runJS("document.title") as? String == "Form", "Chrome runs js in its isolated world")
        // Through the tool the refusal comes before any AppleScript, so no Safari is needed.
        expectError(.refused, containing: "main world") {
            _ = try BrowserTool().call(["action": "js", "engine": "apple_events", "browser": "Safari", "code": "1"])
        }
    }

    @Test func consoleAndQuitAreRefused() {
        let (e, _, _) = engine()
        expectError(.unsupported, containing: "console") { _ = try e.console(limit: 5) }
        expectError(.unsupported, containing: "does not close the user's browser") { try e.quit() }
    }
}
