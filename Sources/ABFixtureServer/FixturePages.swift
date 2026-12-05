/// Built-in fixture pages. Every page is static and has no timers, so its content is deterministic.
public enum FixturePages {
    public static func response(path: String, port: Int) -> FixtureResponse? {
        switch path {
        case "/shadow.html": FixtureResponse(body: shadow)
        case "/inner.html": FixtureResponse(body: inner)
        case "/frames.html": FixtureResponse(body: frames(port: port))
        default: nil
        }
    }

    /// One button in an open shadow root and one in a closed shadow root.
    static let shadow = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Shadow</title></head>
        <body>
          <h1>Shadow DOM</h1>
          <button>Light action</button>
          <div id="open-host"></div>
          <div id="closed-host"></div>
          <script>
            document.getElementById('open-host').attachShadow({mode: 'open'}).innerHTML =
              '<button>Open shadow action</button>';
            document.getElementById('closed-host').attachShadow({mode: 'closed'}).innerHTML =
              '<button>Closed shadow action</button>';
          </script>
        </body>
        </html>
        """

    static let inner = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Inner</title></head>
        <body>
          <label>Card number <input type="text" name="card"></label>
          <button>Inner action</button>
        </body>
        </html>
        """

    /// Loaded from `127.0.0.1`: one same-site frame and one cross-site frame (`localhost`).
    static func frames(port: Int) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Frames</title></head>
        <body>
          <h1>Frames</h1>
          <button>Top action</button>
          <iframe title="Same site" src="/inner.html"></iframe>
          <iframe title="Cross site" src="http://localhost:\(port)/inner.html"></iframe>
        </body>
        </html>
        """
    }
}
