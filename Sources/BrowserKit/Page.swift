// Page scripts and page text. Moved from mac-pilot 6965390 mac-cu-src/Browser.swift (see THIRD_PARTY_NOTICES.md).
// These scripts run only in BrowserHub's isolated world (see CDPEngine.evaluate). Unlike mac-cu 2.3.0 they leave
// nothing in the page: no data-mcu attributes and no window globals. The element numbers live in the isolated world.
import Foundation

/// JavaScript declarations that every engine's page read shares, so the element lines are the same in every engine:
/// `clean(s)`, `sel` (the elements a page read numbers), `describe(el, visible)` (an element line without its number),
/// `collect()` (the elements kept, in DOM order, with their index in `querySelectorAll(sel)`) and `readText(limit)`.
/// Elements in the viewport are kept first, up to 500, then elements below or beside it. Nothing here writes to the page.
let pageHelpers = """
    const clean = s => String(s || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
    const sel = 'a[href],button,input,select,textarea,summary,[role=button],[role=link],[role=checkbox],[role=radio],[role=tab],[role=menuitem],[role=option],[role=switch],[role=textbox],[contenteditable=""],[contenteditable=true],[onclick]';
    const isField = el => el.matches('textarea,select') || (el.tagName === 'INPUT' && !/^(submit|button|reset|image|checkbox|radio)$/.test(el.type));
    const labelOf = el => clean(el.getAttribute('aria-label') || (isField(el) ? '' : el.innerText || el.value) || el.title || el.alt);
    const describe = (el, visible) => {
      const field = isField(el), label = labelOf(el);
      const value = el.tagName === 'SELECT' ? el.selectedOptions[0]?.text : el.value;
      let line = el.tagName.toLowerCase() + (el.type && el.tagName !== 'BUTTON' ? '[' + el.type + ']' : '');
      if (el.getAttribute('role')) line += ' role=' + el.getAttribute('role'); if (label) line += ' "' + label + '"';
      if (field && value) line += el.type === 'password' ? ' value=(hidden)' : ' value="' + clean(value) + '"';
      if (el.placeholder) line += ' placeholder="' + clean(el.placeholder) + '"'; if (el.href) line += ' href=' + String(el.href).slice(0, 120);
      if (el.checked) line += ' checked'; if (el.disabled) line += ' disabled'; if (!visible) line += ' offscreen';
      return line;
    };
    const collect = () => {
      const all = document.querySelectorAll(sel), onScreen = [], offScreen = [];
      let total = 0;
      for (let i = 0; i < all.length; i++) {
        const el = all[i], r = el.getBoundingClientRect(), st = getComputedStyle(el);
        if (!r.width || !r.height || st.visibility === 'hidden' || st.display === 'none') continue;
        const visible = r.bottom > 0 && r.top < innerHeight && r.right > 0 && r.left < innerWidth;
        const group = visible ? onScreen : offScreen;
        if (group.length < 500) group.push({el, visible, order: i});
        total++;
      }
      return {selected: onScreen.concat(offScreen.slice(0, 500 - onScreen.length)).sort((a, b) => a.order - b.order), total};
    };
    const readText = limit => {
      const text = (document.body ? document.body.innerText : '').replace(/\\n{3,}/g, '\\n\\n');
      let hash = 0x811c9dc5, secondHash = 5381;
      for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i); hash = Math.imul(hash ^ c, 0x01000193); secondHash = Math.imul(secondHash, 33) ^ c;
      }
      return {text: text.slice(0, limit), textLength: text.length, textHash: hash + ':' + secondHash};
    };
    """

/// Reads the visible interactive elements and the text of the page in BrowserHub's isolated world (CDP engines).
/// Elements keep their numbers across reads of the same document; the numbers live in the isolated world.
func pageScript(textLimit: Int) -> String {
    """
    (() => { \(pageHelpers)
      if (globalThis.__bhPage?.document !== document)
        globalThis.__bhPage = {document, id: crypto.getRandomValues(new Uint32Array(4)).join('.'), ids: new WeakMap(), marked: new Map(), next: 0};
      const state = globalThis.__bhPage, marked = new Map(), out = [];
      let next = state.next;
      const {selected, total} = collect();
      for (const {el, visible} of selected) {
        const n = state.ids.get(el) ?? next++;
        state.ids.set(el, n); marked.set(n, el);
        out.push(n + ' ' + describe(el, visible));
      }
      state.marked = marked; state.next = next;
      return {documentID: state.id, title: document.title, url: location.href, ready: document.readyState,
              elements: out, total, truncated: total > out.length, ...readText(\(textLimit))};
    })()
    """
}

/// Runs `body` with `el` bound to element `index` of the last page read, or returns the "No element" text.
func elementScript(_ index: Int, _ body: String, scroll: Bool = true) -> String {
    "(() => { const state = globalThis.__bhPage, el = state?.document === document ? state.marked.get(\(index)) : undefined; if (!el?.isConnected || el.ownerDocument !== document) return 'No element \(index). Read the page again with the page action.'; \(scroll ? "el.scrollIntoView({block: 'center', behavior: 'instant'});" : "") \(body) })()"
}

/// One read of a page, and the text the `page` action shows for it.
struct BrowserPage {
    let documentID: String?, url: String, header: String, elements: [String]
    let truncated: Bool
    let textHash: String?, textLength: Int, textSection: String, fullPage: String

    init(_ page: [String: Any]) {
        documentID = page.str("documentID")
        url = page.str("url") ?? ""
        header = "Tab: \(page["title"] ?? "") — \(url) (\(page["ready"] ?? ""))"
        elements = page["elements"] as? [String] ?? []
        textHash = page.str("textHash")
        textLength = page.int("textLength") ?? 0
        let shown = page.str("text") ?? ""
        textSection = "Text\(textLength > shown.count ? " (first \(shown.count) of \(textLength) characters; set text_limit for more)" : ""):\n\(shown)"
        truncated = page.bool("truncated") == true
        let cut = truncated ? "\nThe page elements were cut at 500." : ""
        fullPage = "\(header)\n\(elements.count) elements. Use these numbers with click and fill; read the page again after it changes.\n\(elements.joined(separator: "\n"))\(cut)\n\n\(textSection)"
    }

    /// The changes since `previous` of the same document, or the full page when that is shorter or the elements moved.
    func compact(since previous: BrowserPage) -> String {
        guard url == previous.url, truncated == previous.truncated else { return fullPage }
        let old = previous.elements.map { ($0.prefix { $0 != " " }, $0) }
        let new = elements.map { ($0.prefix { $0 != " " }, $0) }
        let oldByID = Dictionary(old, uniquingKeysWith: { first, _ in first })
        let newIDs = Set(new.map(\.0))
        guard old.map(\.0).filter(newIDs.contains) == new.map(\.0).filter({ oldByID[$0] != nil }) else { return fullPage }
        var changes = new.compactMap { id, line -> String? in
            guard let prior = oldByID[id] else { return "+ " + line }
            return line == prior ? nil : "~ " + line
        }
        changes += old.compactMap { id, line in newIDs.contains(id) ? nil : "- " + line }
        guard changes.count * 5 <= max(old.count, new.count) * 2 else { return fullPage }
        let sameText = textHash != nil && textHash == previous.textHash && textSection == previous.textSection
        let delta = ([header == previous.header ? "Page changes (tree:\"full\" for whole page):" : header] + changes
                     + [sameText ? "Text unchanged (\(textLength) chars)." : textSection]).joined(separator: "\n")
        return delta.utf8.count < fullPage.utf8.count ? delta : fullPage
    }
}

/// Reads the page as the `page` action shows it on its first call.
public func readPage(_ engine: BrowserEngine, textLimit: Int = 4000) throws -> (text: String, elements: [String]) {
    let page = BrowserPage(try engine.pageData(textLimit: textLimit))
    return (page.fullPage, page.elements)
}

func waitForPage(_ engine: BrowserEngine, selector: String?, seconds: Double) throws -> String {
    let check = "document.readyState === 'complete'" + (selector.map { " && !!document.querySelector(\(jsString($0)))" } ?? "")
    let end = Date().addingTimeInterval(min(max(seconds, 0.5), 30)); usleep(300_000)
    while Date() < end {
        do { if try engine.evaluate(check) as? Bool == true { return "ready" } }
        catch let e as BrowserError where e.kind == .missingTab { throw e }
        catch let e as BrowserError where e.kind == .unsupported { return "done; BrowserHub cannot check the page. " + e.message }
        catch {}
        usleep(250_000)
    }
    throw BrowserError(.timeout, "The page was not ready after \(Int(seconds)) seconds" + (selector.map { " (selector \($0))" } ?? "") + ".")
}
