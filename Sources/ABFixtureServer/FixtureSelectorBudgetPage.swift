/// The page for `text=` / `role=` selectors and snapshot budgets.
///
/// Its parts sit at fixed places in a 1280×800 viewport: the top content is visible, one button is hidden
/// by an `overflow: hidden` box, and a far section starts 2000 pixels further down. Text and controls
/// appear in the main document, a closed shadow root, a same-site frame and a cross-site frame.
extension FixturePages {
    static func selectorsAndBudgets(port: Int) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Selector lab</title>
        <style>
          body { margin: 8px; font: 16px sans-serif; }
          #clip { width: 300px; height: 40px; overflow: hidden; }
          iframe { width: 400px; height: 90px; border: 1px solid #888; }
          .spacer { height: 2000px; }
        </style></head>
        <body>
          <h1>Selector lab</h1>
          <p id="intro">Welcome to the selector lab</p>
          <p id="ghost" style="visibility: hidden">Ghost paragraph</p>
          <h2>Account</h2>
          <form aria-label="Account form" onsubmit="return false">
            <label>Full name <input id="full-name" type="text"></label>
            <label>Secret code <input id="secret" type="password" value="s3cr3t-value"></label>
            <button type="button" id="save" onclick="document.getElementById('status').textContent = \
        'Saved ' + document.getElementById('full-name').value">Save profile</button>
            <button type="button" id="save-all">Save all</button>
          </form>
          <div id="status" role="status">Idle</div>
          <ul id="fruits"><li>Apple</li><li>Banana</li><li>Cherry</li></ul>
          <button id="add" onclick="const li = document.createElement('li'); li.textContent = 'Durian'; \
        document.getElementById('fruits').appendChild(li);">Add fruit</button>
          <button id="remove" onclick="document.getElementById('fruits').firstElementChild?.remove()">\
        Remove fruit</button>
          <div id="clip"><button id="clip-top">Clip top</button><div style="height: 200px"></div>\
        <button id="clip-hidden">Clip hidden</button></div>
          <div id="shadow-host"></div>
          <iframe title="Same frame" src="/selector-frame.html?name=Same"></iframe>
          <iframe title="Cross frame" src="http://localhost:\(port)/selector-frame.html?name=Cross"></iframe>
          <div class="spacer"></div>
          <h2 id="far">Far section</h2>
          <button id="far-btn" onclick="this.textContent = 'Far clicked'">Far away button</button>
          <script>
            const root = document.getElementById('shadow-host').attachShadow({mode: 'closed'});
            root.innerHTML = '<p>Shadow greeting</p>' +
              '<button onclick="this.textContent = \\'Shadow clicked\\'">Shadow action</button>';
          </script>
        </body>
        </html>
        """
    }

    /// A frame of the selector page. `name` is `Same` or `Cross`; anything else is answered with `Other`.
    static func selectorFrame(query: String) -> String {
        let name = ["name=Same": "Same", "name=Cross": "Cross"][query] ?? "Other"
        return """
            <!doctype html>
            <html lang="en">
            <head><meta charset="utf-8"><title>\(name) frame</title></head>
            <body>
              <label>\(name) field <input type="text" id="frame-field"></label>
              <button onclick="this.textContent = '\(name) clicked'">\(name) frame action</button>
            </body>
            </html>
            """
    }
}
