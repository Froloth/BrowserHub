import ABCore
import ABFixtureServer
import Foundation
import NIOPosix
import Synchronization
import Testing

/// Pages for the hover, select, drag, scroll and replay tests of the real CLI. They live in the test
/// target: the fixture server takes a handler, so no shared fixture has to change for them.
enum PointerPages {
    static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    /// Starts a server for these pages and stops it when `body` is done.
    ///
    /// `/shift.html` counts its visits: from the second one on it starts with three buttons the first
    /// visit did not have, so every `@eN` ref of the page names another element than before.
    static func withServer(_ body: (FixtureServer) async throws -> Void) async throws {
        let visits = Mutex(0)
        let server = try await FixtureServer.start(group: group) { request in
            switch request.path {
            case "/pointer.html":
                return FixtureResponse(body: pointerPage)
            case "/shift.html":
                let visit = visits.withLock { count in
                    count += 1
                    return count
                }
                return FixtureResponse(body: shiftPage.replacingOccurrences(of: "__VISIT__", with: String(visit)))
            case "/done.html":
                return FixtureResponse(body: "<!doctype html><title>Done</title><p id=\"result\">done</p>")
            default:
                return nil
            }
        }
        do {
            try await body(server)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    /// The `@eN` ref of the first line of a text snapshot that shows this role and name.
    static func ref(_ role: String, _ name: String, in snapshot: String) throws -> String {
        let marker = "- \(role) \"\(name)\" @e"
        let line = try #require(snapshot.split(separator: "\n").first { $0.contains(marker) }, "no \(role) \(name)")
        let tail = try #require(line.range(of: marker)).upperBound
        return "@e" + line[tail...].prefix(while: \.isNumber)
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

    /// One of each kind of target. `Finish` leaves for `/done.html` with what happened in the query:
    /// which buttons were clicked, what the field and the select hold, what was dropped, and how far
    /// the page scrolled.
    static let shiftPage = #"""
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>Shift</title>
        <style>
          body { margin: 0; font: 14px sans-serif; }
          button, input, select, a { margin: 4px; }
          #spacer { height: 3000px; }
        </style>
        </head>
        <body>
          <div id="promo"></div>
          <button type="button" data-testid="add">Add item</button>
          <input name="item" aria-label="Item">
          <button type="button" id="menu">Menu</button>
          <label>Color
            <select id="color">
              <option value="r">Red</option>
              <option value="g">Green</option>
            </select>
          </label>
          <button type="button" draggable="true" data-testid="card">Card</button>
          <button type="button" data-testid="bin">Bin</button>
          <a data-testid="finish" href="/done.html">Finish</a>
          <div id="spacer"></div>
        <script>
          const visit = __VISIT__;
          const state = { add: 0, promo: 0, hover: 0, drop: 'none', y: 0 };
          const byTest = (id) => document.querySelector('[data-testid="' + id + '"]');
          if (visit > 1) {
            for (const name of ['Promo one', 'Promo two', 'Promo three']) {
              const promo = document.createElement('button');
              promo.type = 'button';
              promo.textContent = name;
              promo.addEventListener('click', () => { state.promo += 1; });
              document.getElementById('promo').append(promo);
            }
          }
          byTest('add').addEventListener('click', () => { state.add += 1; });
          document.getElementById('menu').addEventListener('mouseenter', () => { state.hover = 1; });
          byTest('card').addEventListener('dragstart', (event) => event.dataTransfer.setData('text/plain', 'card'));
          byTest('bin').addEventListener('dragover', (event) => event.preventDefault());
          byTest('bin').addEventListener('drop', (event) => {
            event.preventDefault();
            state.drop = event.dataTransfer.getData('text/plain');
          });
          window.addEventListener('scroll', () => { state.y = Math.max(state.y, Math.round(window.scrollY)); });
          const summary = () => 'visit=' + visit + '&add=' + state.add + '&promo=' + state.promo
            + '&hover=' + state.hover + '&item=' + encodeURIComponent(document.querySelector('[name=item]').value)
            + '&color=' + document.getElementById('color').value + '&drop=' + state.drop + '&y=' + state.y;
          byTest('finish').addEventListener('click', () => { byTest('finish').href = '/done.html?' + summary(); });
        </script>
        </body>
        </html>
        """#
}
