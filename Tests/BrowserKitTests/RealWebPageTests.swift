// Real-web page shapes seen on live sites, run against BrowserKit at its CDP boundary: a post inside a same-origin
// frame (blog.naver.com #mainFrame), a fixed promo modal with an unlabelled close image (AliExpress) and a link that
// opens a new tab. The production page scripts run on a small DOM in JavaScriptCore with frames, stacking and
// scrolling; the test records what Chrome would receive. No browser is started.
import Foundation
import JavaScriptCore
import Testing
@testable import BrowserKit

/// A small DOM: elements with attributes, styles and rectangles (in their document, before scrolling), documents with a
/// viewport, `elementFromPoint` by stacking order, and frames whose `contentDocument` is another document or null.
private let miniDOM = #"""
    const window = globalThis, crypto = {getRandomValues: a => a.fill(7)}, location = {href: 'https://top.example/'};
    const innerWidth = 800, innerHeight = 600;
    let writes = 0, pressed = 0, scrolledIntoView = 0;
    const base = {visibility: 'visible', display: 'block', position: 'static', zIndex: 'auto', cursor: 'auto'};
    const getComputedStyle = el => Object.assign({}, base, el.style);
    const matchOne = (el, s) => {
      const m = /^([a-z0-9]*)((?:\[[^\]]*\])*)$/i.exec(s.trim());
      if (!m) throw new Error('unsupported selector ' + s);
      if (m[1] && el.tagName.toLowerCase() !== m[1].toLowerCase()) return false;
      for (const [, k, , v] of m[2].matchAll(/\[([\w-]+)(?:=("?)([^"\]]*)\2)?\]/g)) {
        if (!(k in el.attrs) || (v !== undefined && el.attrs[k] !== v)) return false;
      }
      return true;
    };
    class El {
      constructor(tag, attrs, props, kids) {
        Object.assign(this, {tagName: tag.toUpperCase(), attrs, rect: [0, 0, 0, 0], style: {}, isConnected: true, children: []}, props);
        for (const kid of kids) { kid.parentElement = this; this.children.push(kid); }
      }
      get id() { return this.attrs.id || ''; }
      get href() { return this.attrs.href || ''; }
      get type() { return this.attrs.type || ''; }
      get alt() { return this.attrs.alt; }
      get innerText() { return 'text' in this ? this.text : this.children.map(c => c.innerText).filter(Boolean).join(' '); }
      get textContent() { return this.innerText; }
      getAttribute(k) { return k in this.attrs ? this.attrs[k] : null; }
      setAttribute() { writes++; }
      removeAttribute() { writes++; }
      matches(s) { return s.split(',').some(part => matchOne(this, part)); }
      closest(s) { for (let n = this; n; n = n.parentElement) if (n.matches(s)) return n; return null; }
      contains(n) { for (; n; n = n.parentElement) if (n === this) return true; return false; }
      querySelectorAll(s) {
        const out = [], walk = n => { for (const c of n.children) { if (c.matches(s)) out.push(c); walk(c); } };
        walk(this); return out;
      }
      getBoundingClientRect() {
        const [l, t, w, h] = this.rect, top = t - this.ownerDocument.defaultView.scrollY;
        return {left: l, top, width: w, height: h, right: l + w, bottom: top + h};
      }
      checkVisibility() { return true; }
      scrollIntoView() { scrolledIntoView++; }
    }
    class View {
      constructor(w, h) { Object.assign(this, {innerWidth: w, innerHeight: h, scrollY: 0, frameElement: null}); }
      getComputedStyle(el) { return getComputedStyle(el); }
      scrollBy(o) { this.scrollY += o.top || 0; }
    }
    const own = (doc, el) => { el.ownerDocument = doc; el.children.forEach(c => own(doc, c)); };
    class Doc {
      constructor(url, view, html) {
        Object.assign(this, {URL: url, defaultView: view, documentElement: html, body: html.children[0], title: 'fixture',
                             readyState: 'complete', visibilityState: 'visible'});
        html.parentElement = null; own(this, html);
      }
      querySelectorAll(s) { return this.documentElement.querySelectorAll(s); }
      elementFromPoint(x, y) {
        if (x < 0 || y < 0 || x >= this.defaultView.innerWidth || y >= this.defaultView.innerHeight) return null;
        let best = null, bestZ = -Infinity;
        const walk = (n, z) => {
          for (const c of n.children) {
            const cz = Math.max(z, Number(c.style.zIndex) || 0), r = c.getBoundingClientRect();
            if (c.isConnected && r.width && x >= r.left && x < r.right && y >= r.top && y < r.bottom && cz >= bestZ) { best = c; bestZ = cz; }
            walk(c, cz);
          }
        };
        walk(this.documentElement, 0);
        return best;
      }
    }
    const E = (tag, attrs, props, ...kids) => new El(tag, attrs || {}, props || {}, kids);
    const makeDoc = (url, w, h, text, ...kids) =>
      new Doc(url, new View(w, h), E('html', {}, {rect: [0, 0, w, 10000]}, E('body', {}, {rect: [0, 0, w, 10000], text}, ...kids)));
    const frame = (attrs, rect, inner) => {
      const f = E('iframe', attrs, {rect, contentDocument: inner || null});
      if (inner) inner.defaultView.frameElement = f;
      return f;
    };
    const add = (parent, el) => { el.parentElement = parent; parent.children.push(el); own(parent.ownerDocument, el); };
    void 0;
    """#

/// A tab whose page is `miniDOM` plus a scenario script. Runtime.evaluate runs in JavaScriptCore; Input.* is recorded.
private final class FramedTab: CDPTransport {
    let appName = "fixture"
    let pid: pid_t? = nil
    var world: IsolatedWorld?
    private let js = JSContext()!
    var input: [String] = []
    /// The tab ids `tabs()` lists, nil to fail like an engine without a tab list; tabs added when the mouse is pressed,
    /// and tabs that appear only once `tabs()` was called this many times.
    var tabIDs: [String]? = ["A"]
    var tabsOnPress: [String] = []
    var lateTab: (calls: Int, id: String)?
    private(set) var tabCalls = 0

    init(_ scenario: String) {
        page(miniDOM)
        page(scenario)
    }

    @discardableResult func page(_ script: String) -> Any? {
        let value = js.evaluateScript(script)
        if let error = js.exception { js.exception = nil; Issue.record("page script failed: \(error)") }
        return value?.toObject()
    }

    func cdp(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        switch method {
        case "Page.getFrameTree": return ["frameTree": ["frame": ["id": "main"]]]
        case "Page.createIsolatedWorld": return ["executionContextId": 7]
        case "Runtime.evaluate":
            let value = js.evaluateScript(params["expression"] as? String ?? "")
            if let error = js.exception {
                js.exception = nil
                return ["exceptionDetails": ["exception": ["value": error.toObject() ?? NSNull(), "description": error.toString() ?? ""]]]
            }
            return ["result": ["value": value?.toObject() ?? NSNull()]]
        case "Input.dispatchMouseEvent":
            let type = params["type"] as? String ?? ""
            input.append("\(type) \(params["x"] ?? "") \(params["y"] ?? "")")
            if type == "mousePressed" { page("pressed++; void 0"); tabIDs? += tabsOnPress }
            return [:]
        case "Input.dispatchKeyEvent": input.append("\(params["type"] ?? "") \(params["key"] ?? "")"); return [:]
        case "Input.insertText": input.append("insertText \(params["text"] ?? "")"); return [:]
        default: throw BrowserError(.browser, "Unexpected CDP method \(method)")
        }
    }
    func requests() throws -> [[String: Any]] { [] }
    func tabs() throws -> String {
        tabCalls += 1
        guard var ids = tabIDs else { throw BrowserError(.unsupported, "no tab list") }
        if let late = lateTab, tabCalls >= late.calls { ids.append(late.id) }
        return "Tabs (id, * = the tab BrowserHub works on):\n" + ids.enumerated().map { "\($1)\($0 == 0 ? " *" : "") title — https://x.example/" }.joined(separator: "\n")
    }
    func nav(_ action: String, _ argument: String) throws {}
    func quit() throws {}
}

private func expectRefusal(containing texts: [String], _ operation: () throws -> Void) {
    do { try operation(); Issue.record("expected a refusal containing \(texts)") }
    catch let error as BrowserError {
        #expect(error.kind == .refused)
        for text in texts { #expect(error.message.contains(text), "\(error.message)") }
    } catch { Issue.record("unexpected error \(error)") }
}

/// The number of the element line that contains `text`.
private func number(of text: String, in elements: [String]) -> Int? {
    elements.first { $0.contains(text) }.flatMap { Int($0.prefix { $0 != " " }) }
}

/// blog.naver.com: the post is in a same-origin frame taller than the viewport; an ad is in a cross-origin frame.
private let blogScenario = #"""
    const post = makeDoc('https://blog.example/PostView?logNo=1', 800, 2000, 'Post title\nPost body of the blog',
      E('a', {href: 'https://blog.example/like'}, {rect: [10, 50, 80, 20], text: 'Like'}),
      E('button', {}, {rect: [10, 1500, 80, 20], text: 'Comment'}));
    const mainFrame = frame({id: 'mainFrame', src: 'https://blog.example/PostView?logNo=1'}, [0, 100, 800, 2000], post);
    const document = makeDoc('https://blog.example/', 800, 600, '',
      E('a', {href: 'https://blog.example/home'}, {rect: [0, 0, 100, 20], text: 'Home'}),
      mainFrame,
      frame({src: 'https://ads.example/widget'}, [400, 0, 300, 50]),
      frame({src: 'https://track.example/pixel'}, [0, 0, 0, 0]));
    void 0;
    """#

@Suite struct SameOriginFrames {
    @Test func framesAddTheirTextAndElementsAndNameTheFramesThatCannotBeRead() throws {
        let tab = FramedTab(blogScenario), engine = CDPEngine(tab)
        let page = try readPage(engine)
        #expect(page.elements == [
            "0 a \"Home\" href=https://blog.example/home",
            "1 a \"Like\" href=https://blog.example/like",
            "2 button \"Comment\" offscreen",
        ])
        #expect(page.text.contains("Cross-origin iframes: 1 (https://ads.example/widget); BrowserHub cannot read or number what is inside them.\nText:\n"))
        #expect(page.text.hasSuffix("Text:\n[frame https://blog.example/PostView?logNo=1]\nPost title\nPost body of the blog"))
        #expect(!page.text.contains("track.example"), "a frame without size is not named")
        #expect(tab.page("writes") as? Int == 0)
    }

    @Test func aRereadOfTheSameDocumentKeepsTheNumbersAndIsCompact() throws {
        let tab = FramedTab(blogScenario), engine = CDPEngine(tab)
        let first = BrowserPage(try engine.pageData(textLimit: 4000))
        let second = BrowserPage(try engine.pageData(textLimit: 4000))
        #expect(first.elements == second.elements)
        #expect(second.compact(since: first) == "Page changes (tree:\"full\" for whole page):\nText unchanged (\(first.textLength) chars).")
    }

    @Test func aFrameElementIsClickedAtItsPointInTheViewport() throws {
        let tab = FramedTab(blogScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        #expect(try engine.click(1) == "clicked at (50, 160)")
        #expect(tab.input == ["mouseMoved 50.0 160.0", "mousePressed 50.0 160.0", "mouseReleased 50.0 160.0"])
    }

    @Test func anOffscreenFrameElementScrollsThePageAroundTheFrame() throws {
        let tab = FramedTab(blogScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        #expect(try engine.click(2) == "clicked at (50, 300)")
        #expect(tab.page("document.defaultView.scrollY") as? Int == 1310)
        #expect(tab.page("pressed") as? Int == 1)
    }

    @Test func anElementCoveredInsideItsFrameIsRefusedWithItsOverlay() throws {
        let tab = FramedTab(blogScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.page("add(post.body, E('div', {class: 'cookie-banner consent wide'}, {rect: [0, 40, 800, 60], text: 'We use cookies', style: {position: 'fixed', zIndex: '5'}})); void 0")
        expectRefusal(containing: ["Element 1 is covered by div.cookie-banner.consent \"We use cookies\".",
                                   "Dismiss the overlay first (click its close control or press Escape)."]) { _ = try engine.click(1) }
        #expect(tab.input.isEmpty)
    }

    @Test func aFrameCoveredInThePageIsRefused() throws {
        let tab = FramedTab(blogScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.page("add(document.body, E('div', {id: 'gnb'}, {rect: [0, 140, 800, 40], text: 'Menu'})); void 0")
        expectRefusal(containing: ["Element 1 is covered by div#gnb \"Menu\"."]) { _ = try engine.click(1) }
        #expect(tab.input.isEmpty)
    }

    @Test func anElementOfARemovedFrameIsMissing() throws {
        let tab = FramedTab(blogScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.page("mainFrame.isConnected = false")
        expectRefusal(containing: ["No element 1."]) { _ = try engine.click(1) }
        #expect(tab.input.isEmpty)
    }
}

/// AliExpress: a fixed promo modal over the page with an unlabelled close image and a pointer icon.
private let modalScenario = #"""
    const document = makeDoc('https://shop.example/', 800, 600, 'Shop',
      E('input', {type: 'text', id: 'search'}, {rect: [10, 10, 200, 20]}),
      E('img', {class: 'logo', src: 'https://shop.example/logo.png'}, {rect: [700, 10, 50, 20], style: {cursor: 'pointer'}}),
      E('div', {class: 'image-poplayer-modal'}, {rect: [0, 0, 800, 600], style: {position: 'fixed', zIndex: '1000'}},
        E('div', {class: 'poplayer-content'}, {rect: [200, 100, 400, 400]},
          E('img', {class: 'pop-close-btn', src: 'https://shop.example/close.png', alt: ''}, {rect: [580, 100, 20, 20]}),
          E('img', {class: 'banner', src: 'https://shop.example/sale.jpg', alt: ''}, {rect: [200, 140, 400, 300]}),
          E('i', {class: 'iconfont next'}, {rect: [560, 460, 20, 20], style: {cursor: 'pointer'}}))));
    void 0;
    """#

@Suite struct OverlayControls {
    @Test func unlabelledCloseControlsOfAFixedModalAreListedWithAName() throws {
        let tab = FramedTab(modalScenario), engine = CDPEngine(tab)
        let page = try readPage(engine)
        #expect(page.elements == [
            "0 input[text]",
            "1 img \"close overlay (.pop-close-btn)\"",
            "2 i \"overlay control (.iconfont.next)\"",
        ])
        #expect(!page.text.contains("logo") && !page.text.contains("banner"), "pointer images outside the overlay and plain images stay out")
        #expect(!page.text.contains("Cross-origin"))
    }

    @Test func aFieldUnderTheModalIsRefusedWithTheModalsClassAndAHint() throws {
        let tab = FramedTab(modalScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        do { _ = try engine.fill(0, "phone case"); Issue.record("expected a refusal") }
        catch let error as BrowserError {
            #expect(error.kind == .refused)
            #expect(error.message == "Element 0 is covered by div.image-poplayer-modal \"\". Dismiss the overlay first (click its close control or press Escape).")
        }
        #expect(tab.input.isEmpty)
    }

    @Test func theCloseImageIsClickedWithRealMouseEvents() throws {
        let tab = FramedTab(modalScenario), engine = CDPEngine(tab)
        let page = try readPage(engine)
        let close = try #require(number(of: "pop-close-btn", in: page.elements))
        #expect(try engine.click(close) == "clicked at (590, 110)")
        #expect(tab.page("pressed + writes") as? Int == 1)
    }

    @Test func aPageWithoutOverlaysListsOnlyItsInteractiveElements() throws {
        let tab = FramedTab(modalScenario), engine = CDPEngine(tab)
        tab.page("document.body.children.pop(); void 0")
        #expect(try readPage(engine).elements == ["0 input[text]"])
    }
}

/// A link with target=_blank and a button, for the tab a click opens.
private let linkScenario = #"""
    const document = makeDoc('https://news.example/', 800, 600, 'News',
      E('a', {href: 'https://news.example/story', target: '_blank'}, {rect: [10, 10, 100, 20], text: 'Story'}),
      E('button', {}, {rect: [10, 50, 100, 20], text: 'Share'}));
    void 0;
    """#

@Suite struct NewTabs {
    @Test func aTabTheClickOpenedIsNamed() throws {
        let tab = FramedTab(linkScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.tabsOnPress = ["B"]
        #expect(try engine.click(0) == "clicked at (60, 20) (opened tab B; use select_tab to switch)")
    }

    @Test func aLinkWaitsBrieflyForItsTab() throws {
        let tab = FramedTab(linkScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.lateTab = (calls: 4, id: "C")
        #expect(try engine.click(0) == "clicked at (60, 20) (opened tab C; use select_tab to switch)")
        #expect(tab.tabCalls == 4)
    }

    @Test func otherClicksLookOnceAndDoNotWait() throws {
        let tab = FramedTab(linkScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.lateTab = (calls: 3, id: "C")
        #expect(try engine.click(1) == "clicked at (60, 60)")
        #expect(tab.tabCalls == 2)
    }

    @Test func withoutATabListTheClickIsReportedAsBefore() throws {
        let tab = FramedTab(linkScenario), engine = CDPEngine(tab)
        _ = try readPage(engine)
        tab.tabIDs = nil
        #expect(try engine.click(0) == "clicked at (60, 20)")
        #expect(tab.tabCalls == 1)
    }

    @Test func fillLooksForNoTab() throws {
        let tab = FramedTab(linkScenario), engine = CDPEngine(tab)
        tab.page("add(document.body, E('textarea', {}, {rect: [10, 90, 100, 20]})); void 0")
        let page = try readPage(engine)
        #expect(try engine.fill(try #require(number(of: "textarea", in: page.elements)), "hi") == "filled")
        #expect(tab.tabCalls == 0)
    }
}
