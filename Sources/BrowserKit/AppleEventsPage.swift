// Page scripts of the apple_events engine and the element numbers that BrowserHub keeps for them.
// Safari runs Apple Events JavaScript in the page's main world (Chrome runs it in an isolated world). So unlike mac-cu
// 2.3.0 these scripts are expressions that leave nothing behind: no window globals, no data-mcu attributes, no console
// wrappers. Each call starts from nothing, and BrowserHub keeps the element numbers (migration plan, core rule).
import Foundation

/// How BrowserHub finds element `n` of a page read again: its position in `querySelectorAll(sel)`, a hash of what does
/// not change when the element is used (tag, type, id, name, role, labels, href), and whether that hash was unique in the
/// read. Values, checked state and position on screen are not in the hash, so a filled field keeps its number.
struct ElementRef: Equatable {
    let index: Int
    let key: String
    let unique: Bool
}

/// The numbers of one document (one `performance.timeOrigin`). Numbers are never reused within the document.
struct DocumentNumbers {
    private(set) var refs: [Int: ElementRef] = [:]
    private var next = 0

    /// Numbers the elements of a new read of this document. An element keeps the number of the earlier element with the
    /// same key, taken in DOM order; others get new numbers. Only the elements of this read keep numbers.
    mutating func number(_ items: [(index: Int, key: String)], truncated: Bool) -> [Int] {
        var pool: [String: [Int]] = [:]
        for (n, ref) in refs.sorted(by: { $0.value.index < $1.value.index }) { pool[ref.key, default: []].append(n) }
        var counts: [String: Int] = [:]
        for item in items { counts[item.key, default: 0] += 1 }
        var numbers: [Int] = [], fresh: [Int: ElementRef] = [:]
        for item in items {
            let n: Int
            if var queue = pool[item.key], !queue.isEmpty { n = queue.removeFirst(); pool[item.key] = queue }
            else { n = next; next += 1 }
            fresh[n] = ElementRef(index: item.index, key: item.key, unique: !truncated && counts[item.key] == 1)
            numbers.append(n)
        }
        refs = fresh
        return numbers
    }
}

/// The numbers of the documents read last, newest last, at most 16.
struct PageNumbers {
    private var documents: [(id: String, numbers: DocumentNumbers)] = []

    mutating func number(document: String, _ items: [(index: Int, key: String)], truncated: Bool) -> [Int] {
        var numbers = documents.first { $0.id == document }?.numbers ?? DocumentNumbers()
        documents.removeAll { $0.id == document }
        let result = numbers.number(items, truncated: truncated)
        documents.append((document, numbers))
        if documents.count > 16 { documents.removeFirst() }
        return result
    }

    /// Element `n` in every document that has it, for the script to pick by the document it runs in.
    func refs(_ n: Int) -> [String: ElementRef] {
        Dictionary(documents.compactMap { doc in doc.numbers.refs[n].map { (doc.id, $0) } }, uniquingKeysWith: { _, last in last })
    }
}

/// `key(el)`: the identity hash of `ElementRef`, as two 32-bit hashes in hexadecimal.
private let keyHelper = """
    const key = el => {
      const s = [el.tagName, el.type || '', el.id, el.getAttribute('name') || '', el.getAttribute('role') || '', labelOf(el),
                 el.getAttribute('placeholder') || '', el.getAttribute('href') || ''].join('\\u001f');
      let a = 0x811c9dc5, b = 5381;
      for (let i = 0; i < s.length; i++) { const c = s.charCodeAt(i); a = Math.imul(a ^ c, 0x01000193); b = Math.imul(b, 33) ^ c; }
      return (a >>> 0).toString(16) + '.' + (b >>> 0).toString(16);
    };
    """

/// Reads the page as JSON text: the elements with their index and key (BrowserHub numbers them), the text, and the
/// document's `performance.timeOrigin` as its identity.
func applePageScript(textLimit: Int) -> String {
    """
    (() => { \(pageHelpers)\(keyHelper)
      const {selected, total} = collect();
      const items = selected.map(({el, visible, order}) => [order, key(el), describe(el, visible)]);
      return JSON.stringify({documentID: String(performance.timeOrigin), title: document.title, url: location.href,
                             ready: document.readyState, items, total, truncated: total > items.length, ...readText(\(textLimit))});
    })()
    """
}

/// Runs `body` with `el` bound to element `number`, found again by the rule of `ElementRef`: the document must be the
/// one read, the element at the stored index must have the stored key, or else, when the key was unique in that read,
/// exactly one element of the page may have it now. Otherwise it returns a refusal and `body` does not run.
/// `body` returns a value for JSON, or `{refused: text}`; the script returns `{"value": …}` or `{"refused": "…"}` as JSON text.
func appleElementScript(_ number: Int, refs: [String: ElementRef], _ body: String) -> String {
    let table = refs.map { "\(jsString($0.key)): [\($0.value.index), \(jsString($0.value.key)), \($0.value.unique)]" }.joined(separator: ", ")
    return """
    (() => { \(pageHelpers)\(keyHelper)
      const refuse = text => JSON.stringify({refused: text}), ref = ({\(table)})[String(performance.timeOrigin)];
      if (!ref) return refuse('No element \(number) in this page. Read the page again with the page action.');
      const [index, wanted, unique] = ref, all = document.querySelectorAll(sel);
      let el = all[index];
      if (!el || key(el) !== wanted) {
        el = undefined;
        if (unique) {
          const found = [];
          for (const candidate of all) if (key(candidate) === wanted && found.push(candidate) > 1) break;
          if (found.length === 1) el = found[0];
        }
      }
      if (!el) return refuse('Element \(number) changed since the page was read. Read the page again with the page action.');
      const value = (() => { \(body) })();
      return JSON.stringify(value && typeof value.refused === 'string' ? {refused: value.refused} : {value});
    })()
    """
}

/// The value of an element script, or a `.refused` error with its text.
func appleScriptValue(_ raw: Any?) throws -> Any? {
    guard let text = raw as? String, let data = text.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { throw BrowserError(.browser, "No result from the page. Pages such as chrome:// and the browser's own pages do not run JavaScript.") }
    if let refused = object["refused"] as? String { throw BrowserError(.refused, refused) }
    return object["value"]
}

/// The screen facts of element `el` for a click: refuses a tab that is not shown, a hidden, sizeless or covered element,
/// and, after scrolling it into the viewport when it is outside, returns its center in CSS pixels of the viewport and
/// the viewport that maps it to the screen.
func appleHitTestBody(_ number: Int, scroll: Bool) -> String {
    """
    if (document.visibilityState !== 'visible') return {refused: 'The tab is not shown, so it takes no mouse events. Select it with select_tab and show its window.'};
    const box = () => el.getBoundingClientRect(), v = visualViewport;
    // The part of the viewport that shows the page: innerWidth and innerHeight include scroll bars, the visual
    // viewport does not, so a point on a scroll bar is never taken for the element.
    const w = v && v.width > 0 ? Math.min(innerWidth, v.width) : innerWidth, h = v && v.height > 0 ? Math.min(innerHeight, v.height) : innerHeight;
    if (\(scroll) && (box().bottom <= 0 || box().top >= h || box().right <= 0 || box().left >= w))
      el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'});
    const r = box(), x = r.left + r.width / 2, y = r.top + r.height / 2;
    if (!r.width || !r.height || !el.checkVisibility({checkOpacity: true, checkVisibilityCSS: true}))
      return {refused: 'Element \(number) is hidden or has no size.'};
    if (x < 0 || y < 0 || x >= w || y >= h) return {refused: 'The center of element \(number) is outside the viewport.'};
    const hit = document.elementFromPoint(x, y);
    if (!hit) return {refused: 'No hit at the center of element \(number).'};
    if (hit !== el && !el.contains(hit))
      return {refused: 'Element \(number) is covered by ' + hit.tagName.toLowerCase() + (hit.id ? '#' + hit.id : '') +
        ' "' + (hit.getAttribute('aria-label') || hit.textContent || '').trim().slice(0, 40) + '".'};
    return {x, y, width: innerWidth, height: innerHeight, scale: v ? v.scale : 1, url: location.href.split('#')[0],
            document: String(performance.timeOrigin)};
    """
}

/// What `fill` needs to know about element `el`: field, select menu or other, and whether it takes line breaks.
let appleFieldKindBody = """
    if (el.tagName === 'SELECT') return 'select';
    if (el.isContentEditable || el.tagName === 'TEXTAREA') return 'multiline';
    return el.tagName === 'INPUT' && !/^(submit|button|reset|image|checkbox|radio|file|range|color|hidden)$/.test(el.type) ? 'field' : 'other';
    """

/// The selection of element `el` as [start, length, characters], read in Chrome's isolated world only. In editable
/// content a selection that covers the whole text reads as [0, n, n], any other as [-1, its length, n].
let appleSelectionBody = """
    if (el.isContentEditable) { const s = getSelection().toString(), t = el.innerText; return s === t ? [0, t.length, t.length] : [-1, s.length, t.length]; }
    return [el.selectionStart, el.selectionEnd - el.selectionStart, el.value.length];
    """

/// Whether element `el` has the keyboard focus in a focused document.
let appleFocusBody = "return document.hasFocus() && (document.activeElement === el || el.contains(document.activeElement));"

/// The value of a text field after typing, or null for a password field or an element without a value.
let appleValueBody = "return el.type === 'password' ? null : el.isContentEditable ? el.innerText : (typeof el.value === 'string' ? el.value : null);"

/// Wraps the code of the `js` action: strict mode (an undeclared name throws instead of making a global), no `eval`
/// (a page's Content-Security-Policy may forbid it), and the names the code added to the global object, which pages can
/// see in Safari, reported back. `expression` is true when the code is one expression; otherwise it is a function body
/// that returns its value.
func appleJSWrapper(_ code: String, expression: Bool) -> String {
    let body = expression ? "return (\n\(code)\n);" : code
    return """
    (() => { const before = new Set(Object.getOwnPropertyNames(globalThis));
      let out;
      try { const v = (() => { 'use strict';
    \(body)
      })(); out = {value: v === undefined ? null : v}; } catch (e) { out = {error: String(e)}; }
      const added = Object.getOwnPropertyNames(globalThis).filter(k => !before.has(k));
      if (added.length) out.added = added;
      try { return JSON.stringify(out); } catch (e) { return JSON.stringify({error: 'The result is not JSON: ' + String(e), added: out.added}); }
    })()
    """
}
