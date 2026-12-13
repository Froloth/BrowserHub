import ABChromium
import ABCore
import ABFixtureServer
import Testing

/// A page that writes down every mouse event it gets, so a test can tell a hand's press, moves and
/// release from a click made for it or a line drawn after the fact.
enum LivePointerPage {
    static func routes(path: String, port _: Int) -> FixtureResponse? {
        path == "/live.html" ? FixtureResponse(body: html) : nil
    }

    static let html = #"""
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>Live pointer</title>
        <style>
          body { margin: 0; font: 14px sans-serif; }
          #tap { display: block; width: 120px; height: 30px; }
          #pad { position: relative; width: 400px; height: 40px; background: #dde; }
          #knob { position: absolute; left: 0; top: 5px; width: 30px; height: 30px; background: #36c; }
          #list { margin: 0; padding: 0; }
          #list li { list-style: none; width: 200px; height: 26px; margin: 4px; background: #eee; }
        </style>
        </head>
        <body>
          <button id="tap" type="button">Tap</button>
          <div id="pad"><div id="knob"></div></div>
          <ul id="list">
            <li draggable="true" id="item-a">Alpha</li>
            <li draggable="true" id="item-b">Beta</li>
            <li draggable="true" id="item-c">Gamma</li>
          </ul>
          <pre id="log"></pre>
        <script>
          const byId = (id) => document.getElementById(id);
          const log = (line) => { byId('log').textContent += line + '\n'; };
          const where = (event) => Math.round(event.clientX) + ',' + Math.round(event.clientY);
          for (const type of ['mousedown', 'mouseup', 'click']) {
            document.addEventListener(type, (event) => {
              log([type, event.target.id || 'page', where(event), event.buttons, event.isTrusted].join(' '));
            });
          }
          let grabbed = null;
          byId('knob').addEventListener('mousedown', (event) => { grabbed = event.clientX - byId('knob').offsetLeft; });
          document.addEventListener('mousemove', (event) => {
            if (grabbed === null) return;
            if (event.buttons === 1) byId('knob').style.left = (event.clientX - grabbed) + 'px';
            log(['mousemove', where(event), event.buttons, event.isTrusted].join(' '));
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
        </script>
        </body>
        </html>
        """#

    static func withPage(_ body: (BrowserPage) async throws -> Void) async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group, routes: routes)
        do {
            try await TestBrowser.with { browser in
                let page = try await browser.activePage()
                _ = try await page.open(try PageURL(parsing: server.url("/live.html")))
                try await body(page)
            }
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }
}

/// The held pointer of a person in control, against a real browser: the page gets the press, each move
/// and the release where and when they were sent, as trusted events, and nothing in between.
@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct LivePointerIntegrationTests {
    @Test func aPressAndAReleaseAtOnePointAreExactlyOneTrustedClick() async throws {
        try await LivePointerPage.withPage { page in
            let tap = try await PointerFixture.center(of: "tap", on: page)
            let at = "\(Int(tap.x.rounded())),\(Int(tap.y.rounded()))"
            _ = try await page.viewportPointerDown(x: tap.x, y: tap.y)
            // The press alone clicks nothing: the button is still down.
            #expect(try await PointerFixture.log(page) == ["mousedown tap \(at) 1 true"])
            let released = try await page.viewportPointerUp(x: tap.x, y: tap.y)
            #expect(try await PointerFixture.log(page) == [
                "mousedown tap \(at) 1 true", "mouseup tap \(at) 0 true", "click tap \(at) 0 true"
            ])
            #expect(!released.navigated)
        }
    }

    @Test func aDragReachesThePageAsTheMovesThatWereSentAndNoOthers() async throws {
        try await LivePointerPage.withPage { page in
            let knob = try await PointerFixture.center(of: "knob", on: page)
            let row = Int(knob.y.rounded())
            // A hand does not move in a line of even steps: it lingers, overshoots and comes back.
            let offsets: [Double] = [3, 41, 42, 180, 173, 260]
            _ = try await page.viewportPointerDown(x: knob.x, y: knob.y)
            for offset in offsets {
                let moved = try await page.viewportPointerMove(x: knob.x + offset, y: knob.y, pressed: true)
                #expect(!moved.navigated)
            }
            _ = try await page.viewportPointerUp(x: knob.x + 260, y: knob.y)

            let log = try await PointerFixture.log(page)
            let moves = log.filter { $0.hasPrefix("mousemove") }
            #expect(moves == offsets.map { "mousemove \(Int((knob.x + $0).rounded())),\(row) 1 true" })
            #expect(log.first == "mousedown knob \(Int(knob.x.rounded())),\(row) 1 true")
            #expect(log.contains("knob 260"))
            // One press and one release, and the release of a drag is no click on anything else.
            #expect(log.filter { $0.hasPrefix("mousedown") }.count == 1)
            #expect(log.filter { $0.hasPrefix("mouseup") }.count == 1)
            #expect(!log.contains { $0.hasPrefix("click tap") })
            let left = try await PointerFixture.text(page, "document.getElementById('knob').offsetLeft")
            #expect(left == "260")
        }
    }

    @Test func aMoveWithoutTheButtonIsAHoverAndTheOldDragStillWorks() async throws {
        try await LivePointerPage.withPage { page in
            let knob = try await PointerFixture.center(of: "knob", on: page)
            _ = try await page.viewportPointerMove(x: knob.x + 50, y: knob.y, pressed: false)
            #expect(try await PointerFixture.log(page).isEmpty)
            _ = try await page.viewportDrag(fromX: knob.x, fromY: knob.y, toX: knob.x + 100, toY: knob.y)
            #expect(try await PointerFixture.log(page).contains("knob 100"))
        }
    }

    @Test func aHeldDragCarriesADraggableElementToWhereItIsReleased() async throws {
        try await LivePointerPage.withPage { page in
            let first = try await PointerFixture.center(of: "item-a", on: page)
            let last = try await PointerFixture.center(of: "item-c", on: page)
            _ = try await page.viewportPointerDown(x: first.x, y: first.y)
            for step in 1...6 {
                let y = first.y + (last.y - first.y) * Double(step) / 6
                _ = try await page.viewportPointerMove(x: first.x + 4, y: y, pressed: true)
            }
            _ = try await page.viewportPointerUp(x: first.x + 4, y: last.y)
            let log = try await PointerFixture.log(page)
            #expect(log.contains("dragstart item-a"))
            #expect(log.contains("drop item-a on item-c"))
            let order = try await PointerFixture.text(
                page, "Array.from(document.querySelectorAll('#list li')).map((item) => item.id).join()")
            #expect(order == "item-b,item-c,item-a")
        }
    }
}
