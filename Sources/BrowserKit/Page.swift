// Page scripts and page text. Moved from mac-pilot 6965390 mac-cu-src/Browser.swift (see THIRD_PARTY_NOTICES.md).
// These scripts run only in BrowserHub's isolated world (see CDPEngine.evaluate). Unlike mac-cu 2.3.0 they leave
// nothing in the page: no data-mcu attributes and no window globals. The element numbers live in the isolated world.
import Foundation

/// JavaScript declarations for an element that may sit in a same-origin frame of the page, shared by page reads and
/// element scripts: `frameChain(el)` (the frame elements from `el`'s document up to the page, innermost first, or null when
/// one is gone or more than 4 deep), `styleOf(el)`, `classHint(el)` (`#id.class1.class2`), `inOverlay(el)` (inside a
/// dialog or a fixed layer that is raised or covers a quarter of its viewport) and `reveal(el, chain)` (scrolls `el` into
/// view in its frame and every frame around it). Nothing here writes to the page.
let frameHelpers = """
    const frameChain = el => {
      const chain = [];
      for (let doc = el.ownerDocument; doc !== document; doc = chain[chain.length - 1].ownerDocument) {
        const frame = doc && doc.defaultView && doc.defaultView.frameElement;
        if (!frame || !frame.isConnected || chain.length >= 4) return null;
        chain.push(frame);
      }
      return chain;
    };
    const viewSize = doc => doc === document ? {w: innerWidth, h: innerHeight} : {w: doc.defaultView.innerWidth, h: doc.defaultView.innerHeight};
    const styleOf = el => { const view = el.ownerDocument !== document && el.ownerDocument?.defaultView; return view ? view.getComputedStyle(el) : getComputedStyle(el); };
    const classHint = el => (typeof el.id === 'string' && el.id ? '#' + el.id : '') +
      String((el.getAttribute && el.getAttribute('class')) || '').trim().split(/\\s+/).filter(Boolean).slice(0, 2).map(c => '.' + c).join('');
    const isDialog = el => el.getAttribute('aria-modal') === 'true' || /^(dialog|alertdialog)$/.test(el.getAttribute('role') || '') || (el.tagName === 'DIALOG' && !!el.open);
    const isOverlay = (el, w, h) => {
      if (isDialog(el)) return true;
      const st = styleOf(el); if (st.position !== 'fixed') return false;
      const r = el.getBoundingClientRect();
      return (parseInt(st.zIndex, 10) || 0) > 0 || r.width * r.height >= w * h / 4;
    };
    const inOverlay = el => {
      const {w, h} = el.ownerDocument && el.ownerDocument.defaultView ? viewSize(el.ownerDocument) : {w: innerWidth, h: innerHeight};
      for (let n = el; n && n.tagName; n = n.parentElement) if (isOverlay(n, w, h)) return true;
      return false;
    };
    const reveal = (el, chain) => {
      el.scrollIntoView({block: 'center', behavior: 'instant'});
      for (let level = 0; level < chain.length; level++) {
        const r = el.getBoundingClientRect();
        let x = r.left + r.width / 2, y = r.top + r.height / 2;
        for (let i = 0; i <= level; i++) {
          const b = chain[i].getBoundingClientRect(); x += b.left + (chain[i].clientLeft || 0); y += b.top + (chain[i].clientTop || 0);
        }
        const doc = chain[level].ownerDocument, {w, h} = viewSize(doc), outX = x < 0 || x >= w, outY = y < 0 || y >= h;
        if (outX || outY) doc.defaultView.scrollBy({left: outX ? x - w / 2 : 0, top: outY ? y - h / 2 : 0, behavior: 'instant'});
      }
    };
    """

/// JavaScript declarations that every engine's page read shares, so the element lines are the same in every engine:
/// `clean(s)`, `sel` (the elements a page read numbers), `describe(el, visible, hint)` (an element line without its
/// number; `hint` names an element without a label), `collect(deep)` (the elements kept, in DOM order, with their index in
/// `querySelectorAll(sel)`) and `readText(limit, docs)`. Elements in the viewport are kept first, up to 500, then elements
/// below or beside it. Only a `deep` read (CDP engines) also reads same-origin frames up to 4 deep, after the page's own
/// elements, and the unlabelled close controls of dialogs and fixed overlays; it lists the visible frames it cannot read.
/// Nothing here writes to the page.
let pageHelpers = frameHelpers + """
    const clean = s => String(s || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
    const sel = 'a[href],button,input,select,textarea,summary,[role=button],[role=link],[role=checkbox],[role=radio],[role=tab],[role=menuitem],[role=option],[role=switch],[role=textbox],[contenteditable=""],[contenteditable=true],[onclick]';
    const isField = el => el.matches('textarea,select') || (el.tagName === 'INPUT' && !/^(submit|button|reset|image|checkbox|radio)$/.test(el.type));
    const labelOf = el => clean(el.getAttribute('aria-label') || (isField(el) ? '' : el.innerText || el.value) || el.title || el.alt);
    const describe = (el, visible, hint) => {
      const field = isField(el), label = labelOf(el) || hint;
      const value = el.tagName === 'SELECT' ? el.selectedOptions[0]?.text : el.value;
      let line = el.tagName.toLowerCase() + (el.type && el.tagName !== 'BUTTON' ? '[' + el.type + ']' : '');
      if (el.getAttribute('role')) line += ' role=' + el.getAttribute('role'); if (label) line += ' "' + label + '"';
      if (field && value) line += el.type === 'password' ? ' value=(hidden)' : ' value="' + clean(value) + '"';
      if (el.placeholder) line += ' placeholder="' + clean(el.placeholder) + '"'; if (el.href) line += ' href=' + String(el.href).slice(0, 120);
      if (el.checked) line += ' checked'; if (el.disabled) line += ' disabled'; if (!visible) line += ' offscreen';
      return line;
    };
    const shownBox = (el, st) => { const r = el.getBoundingClientRect(); return r.width && r.height && st.visibility !== 'hidden' && st.display !== 'none' ? r : null; };
    const frameDocs = deep => {
      const docs = [{doc: document, x: 0, y: 0, clip: [0, 0, innerWidth, innerHeight], depth: 0}], blocked = [];
      for (let i = 0; deep && i < docs.length; i++) {
        const {doc, x, y, clip, depth} = docs[i];
        for (const frame of doc.querySelectorAll('iframe,frame')) {
          if (!/^i?frame$/i.test(frame.tagName || '')) continue;
          const r = shownBox(frame, styleOf(frame));
          if (!r) continue;
          let inner = null;
          try { inner = frame.contentDocument; } catch (e) {}
          if (!inner) { blocked.push(String(frame.src || frame.getAttribute('src') || 'about:blank').slice(0, 120)); continue; }
          if (depth >= 4) continue;
          const fx = x + r.left + (frame.clientLeft || 0), fy = y + r.top + (frame.clientTop || 0);
          docs.push({doc: inner, x: fx, y: fy, depth: depth + 1, clip: [Math.max(clip[0], fx), Math.max(clip[1], fy),
            Math.min(clip[2], fx + (frame.clientWidth || r.width)), Math.min(clip[3], fy + (frame.clientHeight || r.height))]});
        }
      }
      return {docs, blocked};
    };
    const overlayControls = (doc, seen, room) => {
      const {w, h} = viewSize(doc), found = [], roots = new Set();
      for (const el of doc.querySelectorAll('[role=dialog],[role=alertdialog],[aria-modal=true],dialog[open]')) if (el.getAttribute && isDialog(el)) roots.add(el);
      for (const [fx, fy] of [[0.5, 0.5], [0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75]])
        for (let n = doc.elementFromPoint(w * fx, h * fy); n && n.tagName; n = n.parentElement) if (isOverlay(n, w, h)) roots.add(n);
      for (const root of roots) {
        const nodes = root.querySelectorAll('img,svg,span,div,i,a');
        for (let i = 0; i < nodes.length && i < 2000 && found.length < room; i++) {
          const el = nodes[i];
          if (seen.has(el)) continue;
          let numbered = false;
          for (let n = el; n && n !== root && !numbered; n = n.parentElement) numbered = n.matches(sel);
          const st = numbered ? null : styleOf(el);
          if (!st || !shownBox(el, st)) continue;
          const name = [el.id, el.getAttribute('class'), el.getAttribute('src'), el.getAttribute('aria-label'), el.getAttribute('alt'), el.getAttribute('title')].join(' ');
          const closes = /close|dismiss|cancel|닫기/i.test(name), tab = el.getAttribute('tabindex'), parent = el.parentElement;
          const pointer = st.cursor === 'pointer' && !(parent && styleOf(parent).cursor === 'pointer');
          if (!closes && !pointer && !(tab != null && tab !== '' && Number(tab) >= 0)) continue;
          seen.add(el);
          found.push({el, hint: (closes ? 'close overlay' : 'overlay control') + (classHint(el) ? ' (' + classHint(el) + ')' : '')});
        }
      }
      return found;
    };
    const collect = deep => {
      const {docs, blocked} = frameDocs(deep), onScreen = [], offScreen = [], seen = new Set();
      let total = 0, order = 0;
      for (const {doc, x, y, clip} of docs) {
        const items = Array.from(doc.querySelectorAll(sel), el => ({el}));
        for (const item of deep ? overlayControls(doc, seen, 40) : []) items.push(item);
        for (const {el, hint} of items) {
          const i = order++, r = el.getBoundingClientRect(), st = doc === document ? getComputedStyle(el) : styleOf(el);
          if (!r.width || !r.height || st.visibility === 'hidden' || st.display === 'none') continue;
          const visible = r.bottom + y > clip[1] && r.top + y < clip[3] && r.right + x > clip[0] && r.left + x < clip[2];
          const group = visible ? onScreen : offScreen;
          if (group.length < 500) group.push({el, visible, order: i, hint});
          total++;
        }
      }
      return {selected: onScreen.concat(offScreen.slice(0, 500 - onScreen.length)).sort((a, b) => a.order - b.order), total, docs, blocked};
    };
    const readText = (limit, docs) => {
      let text = document.body ? document.body.innerText : '';
      for (const {doc} of (docs || []).slice(1)) {
        const inner = doc.body ? doc.body.innerText : '';
        if (inner && inner.trim()) text += (text ? '\\n\\n' : '') + '[frame ' + String(doc.URL || '').slice(0, 120) + ']\\n' + inner;
      }
      text = text.replace(/\\n{3,}/g, '\\n\\n');
      let hash = 0x811c9dc5, secondHash = 5381;
      for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i); hash = Math.imul(hash ^ c, 0x01000193); secondHash = Math.imul(secondHash, 33) ^ c;
      }
      return {text: text.slice(0, limit), textLength: text.length, textHash: hash + ':' + secondHash};
    };
    """

/// Reads the visible interactive elements and the text of the page in BrowserHub's isolated world (CDP engines),
/// together with its same-origin frames and the close controls of its overlays.
/// Elements keep their numbers across reads of the same document; the numbers live in the isolated world.
func pageScript(textLimit: Int) -> String {
    """
    (() => { \(pageHelpers)
      if (globalThis.__bhPage?.document !== document)
        globalThis.__bhPage = {document, id: crypto.getRandomValues(new Uint32Array(4)).join('.'), ids: new WeakMap(), marked: new Map(), next: 0};
      const state = globalThis.__bhPage, marked = new Map(), out = [];
      let next = state.next;
      const {selected, total, docs, blocked} = collect(true);
      for (const {el, visible, hint} of selected) {
        const n = state.ids.get(el) ?? next++;
        state.ids.set(el, n); marked.set(n, el);
        out.push(n + ' ' + describe(el, visible, hint));
      }
      state.marked = marked; state.next = next;
      return {documentID: state.id, title: document.title, url: location.href, ready: document.readyState,
              elements: out, total, truncated: total > out.length, crossOriginFrames: blocked, ...readText(\(textLimit), docs)};
    })()
    """
}

/// Runs `body` with `el` bound to element `index` of the last page read and `frames` to its frame chain (empty in the
/// page itself), or returns the "No element" text. An element of a same-origin frame counts while that frame is in the page.
func elementScript(_ index: Int, _ body: String, scroll: Bool = true) -> String {
    "(() => { \(frameHelpers) const state = globalThis.__bhPage, el = state?.document === document ? state.marked.get(\(index)) : undefined; const frames = el?.isConnected ? frameChain(el) : null; if (!frames) return 'No element \(index). Read the page again with the page action.'; \(scroll ? "reveal(el, frames);" : "") \(body) })()"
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
        let frames = page["crossOriginFrames"] as? [String] ?? []
        let frameNote = frames.isEmpty ? "" : "Cross-origin iframes: \(frames.count) (\(frames.prefix(3).joined(separator: ", "))\(frames.count > 3 ? ", …" : "")); "
            + "BrowserHub cannot read or number what is inside them.\n"
        textSection = frameNote + "Text\(textLength > shown.count ? " (first \(shown.count) of \(textLength) characters; set text_limit for more)" : ""):\n\(shown)"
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
