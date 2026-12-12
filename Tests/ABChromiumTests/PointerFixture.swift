import ABChromium
import ABCore
import ABFixtureServer
import Testing

/// Pages for the hover, select, drag, scroll and viewport-pointer tests. They live in the test target:
/// the fixture server takes a handler, so no shared fixture has to change for them.
enum PointerFixture {
    /// Answers `/pointer.html` and `/fallbacks.html`; any other path is not found.
    static func routes(path: String, port _: Int) -> FixtureResponse? {
        switch path {
        case "/pointer.html": FixtureResponse(body: pointerPage)
        case "/fallbacks.html": FixtureResponse(body: fallbacksPage)
        default: nil
        }
    }

    /// A hover menu, a single and a multiple select, a pointer slider, an HTML5 drag list, a scrolling
    /// box and a tall page. Every handler appends one line to `#log`.
    static let pointerPage = #"""
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>Pointer</title>
        <style>
          body { margin: 0; font: 14px sans-serif; }
          #menu { display: block; width: 120px; height: 30px; }
          #pad { position: relative; width: 300px; height: 40px; background: #dde; }
          #knob { position: absolute; left: 0; top: 5px; width: 30px; height: 30px; background: #36c; }
          #slot { position: absolute; right: 0; top: 5px; width: 30px; height: 30px; background: #9c9; }
          #list { margin: 0; padding: 0; }
          #list li { list-style: none; width: 200px; height: 26px; margin: 4px; background: #eee; }
          #scroller { width: 200px; height: 80px; overflow: auto; }
          #scroller div { height: 900px; }
          #spacer { height: 3000px; }
        </style>
        </head>
        <body>
          <button id="menu" type="button">Menu</button>
          <p id="tip" hidden>Menu is open</p>
          <label>Color
            <select id="color">
              <option value="r">Red</option>
              <option value="g">Green</option>
              <option value="b" disabled>Blue</option>
              <option value="y" label="Sunny">Yellow</option>
            </select>
          </label>
          <label>Toppings
            <select id="toppings" multiple size="3">
              <option value="ham">Ham</option>
              <option value="egg">Egg</option>
              <option value="pea">Pea</option>
            </select>
          </label>
          <input id="plain" aria-label="Plain">
          <div id="pad"><div id="knob"></div><div id="slot"></div></div>
          <ul id="list">
            <li draggable="true" id="item-a">Alpha</li>
            <li draggable="true" id="item-b">Beta</li>
            <li draggable="true" id="item-c">Gamma</li>
          </ul>
          <div id="scroller"><div>Tall content</div></div>
          <pre id="log"></pre>
          <div id="spacer"></div>
        <script>
          const byId = (id) => document.getElementById(id);
          const log = (line) => { byId('log').textContent += line + '\n'; };
          byId('menu').addEventListener('mouseenter', () => { byId('tip').hidden = false; log('hover menu'); });
          byId('menu').addEventListener('contextmenu', (event) => { event.preventDefault(); log('contextmenu menu'); });
          byId('menu').addEventListener('dblclick', () => log('dblclick menu'));
          for (const id of ['color', 'toppings']) {
            for (const type of ['input', 'change']) {
              byId(id).addEventListener(type, (event) => {
                const chosen = Array.from(event.target.selectedOptions).map((option) => option.value).join('+');
                log(type + ' ' + id + ' ' + chosen);
              });
            }
          }
          let grabbed = null;
          byId('knob').addEventListener('mousedown', (event) => { grabbed = event.clientX - byId('knob').offsetLeft; });
          document.addEventListener('mousemove', (event) => {
            if (grabbed !== null && event.buttons === 1) byId('knob').style.left = (event.clientX - grabbed) + 'px';
          });
          document.addEventListener('mouseup', () => {
            if (grabbed !== null) log('knob ' + byId('knob').offsetLeft);
            grabbed = null;
          });
          const list = byId('list');
          list.addEventListener('dragstart', (event) => {
            event.dataTransfer.setData('text/plain', event.target.id);
            log('dragstart ' + event.target.id);
          });
          list.addEventListener('dragover', (event) => event.preventDefault());
          list.addEventListener('drop', (event) => {
            event.preventDefault();
            const moved = byId(event.dataTransfer.getData('text/plain'));
            const onto = event.target.closest('li');
            list.insertBefore(moved, onto.nextSibling);
            log('drop ' + moved.id + ' on ' + onto.id);
          });
          list.addEventListener('dragend', (event) => log('dragend ' + event.target.id));
        </script>
        </body>
        </html>
        """#

    /// Elements with and without the attributes a recording can find them by again.
    static let fallbacksPage = #"""
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Fallbacks</title></head>
        <body>
          <button data-testid="save" id="save-btn" type="button">Save</button>
          <button type="button">Plain action</button>
          <button type="button">Delete</button>
          <button type="button">Delete</button>
          <a href="#more">Read more</a>
          <input name="email" placeholder="you@example.test" value="typed-value-1">
          <input type="password" name="pw" aria-label="Secret" value="topsecret-value">
          <pre id="log"></pre>
        <script>
          document.addEventListener('click', (event) => {
            const button = event.target.closest('button');
            if (button) document.getElementById('log').textContent += button.textContent + '\n';
          });
        </script>
        </body>
        </html>
        """#
}

// MARK: - Reading the page

extension PointerFixture {
    /// Opens `path` of these pages in a fresh browser and runs `body` against the page.
    static func withPage(_ path: String, _ body: (BrowserPage) async throws -> Void) async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group, routes: routes)
        do {
            try await TestBrowser.with { browser in
                let page = try await browser.activePage()
                _ = try await page.open(try PageURL(parsing: server.url(path)))
                try await body(page)
            }
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    /// The value of a JavaScript expression as text.
    static func text(_ page: BrowserPage, _ expression: String) async throws -> String {
        try #require(try await page.eval(expression: "String(\(expression))").value.stringValue)
    }

    /// The lines the page's handlers wrote so far.
    static func log(_ page: BrowserPage) async throws -> [String] {
        try await text(page, "document.getElementById('log').textContent")
            .split(separator: "\n").map(String.init)
    }

    /// The centre of an element in viewport coordinates.
    static func center(of id: String, on page: BrowserPage) async throws -> ViewportPoint {
        let script = "(() => { const r = document.getElementById('\(id)').getBoundingClientRect();"
            + " return [r.x + r.width / 2, r.y + r.height / 2].join(); })()"
        let parts = try await text(page, script).split(separator: ",").compactMap { Double($0) }
        try #require(parts.count == 2)
        return ViewportPoint(x: parts[0], y: parts[1])
    }

    /// The ref number of the first node with this role and name.
    static func ref(role: String, name: String, in nodes: [SnapshotNode]) -> Int? {
        for node in nodes {
            if node.role == role, node.name == name, case .element(let number)? = node.ref { return number }
            if let match = ref(role: role, name: name, in: node.children) { return match }
        }
        return nil
    }
}
