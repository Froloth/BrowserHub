internal import Foundation

/// Built-in fixture pages. Every core page is static and has no unnecessary timers, so behavior is deterministic.
public enum FixturePages {
    public static func response(path: String, port: Int) -> FixtureResponse? {
        handle(FixtureRequest(method: "GET", uri: path, path: path, port: port))
    }

    public static func handle(_ request: FixtureRequest) -> FixtureResponse? {
        if request.method == "GET", let body = staticPages[request.path] {
            return FixtureResponse(body: body)
        }
        switch (request.method, request.path) {
        case ("GET", "/frames.html"):
            return FixtureResponse(body: frames(port: request.port))
        case ("GET", "/selectors-and-budgets.html"):
            return FixtureResponse(body: selectorsAndBudgets(port: request.port))
        case ("GET", "/selector-frame.html"):
            return FixtureResponse(body: selectorFrame(query: request.query))
        case ("GET", "/login"):
            let hasError = queryParameters(request.query)["error"] == "1"
            return FixtureResponse(body: login(port: request.port, hasError: hasError))
        case ("POST", "/login"):
            return handleLoginPost(request)
        case ("GET", "/dashboard"):
            if request.cookie("ab_session") == "signed-in" {
                return FixtureResponse(body: dashboard)
            }
            return FixtureResponse(status: 303, headers: [("Location", "/login")], body: "")
        case ("POST", "/logout"):
            return FixtureResponse(
                status: 303,
                headers: [
                    ("Set-Cookie", "ab_session=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax"),
                    ("Location", "/login")
                ],
                body: ""
            )
        default:
            return phase2Response(request)
        }
    }

    /// GET pages whose body depends on nothing in the request.
    private static let staticPages: [String: String] = [
        "/shadow.html": shadow,
        "/inner.html": inner,
        "/payment-frame.html": paymentFrame,
        "/reset": reset,
        "/controls.html": controls,
        "/spa.html": spa,
        "/tabs.html": tabs,
        "/popup.html": popup
    ]

    private static func handleLoginPost(_ request: FixtureRequest) -> FixtureResponse {
        let fields = queryParameters(request.body)
        if fields["email"] == "agent@example.test", fields["password"] == "correct-horse-battery-staple" {
            let maxAge = fields["remember"] == "1" ? "; Max-Age=3600" : ""
            return FixtureResponse(
                status: 303,
                headers: [
                    ("Set-Cookie", "ab_session=signed-in; Path=/; HttpOnly; SameSite=Lax\(maxAge)"),
                    ("Location", "/dashboard")
                ],
                body: ""
            )
        }
        return FixtureResponse(status: 303, headers: [("Location", "/login?error=1")], body: "")
    }

    static func queryParameters(_ encoded: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in encoded.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawKey = parts.first else { continue }
            let rawValue = parts.count > 1 ? parts[1] : ""
            let key = decodeFormComponent(String(rawKey))
            let value = decodeFormComponent(String(rawValue))
            result[key] = value
        }
        return result
    }

    private static func decodeFormComponent(_ text: String) -> String {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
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
          <button onclick="this.textContent='Inner clicked'">Inner action</button>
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

    static let paymentFrame = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Payment</title></head>
        <body>
          <label>Card number <input type="text" name="card"></label>
        </body>
        </html>
        """

    static func login(port: Int, hasError: Bool) -> String {
        let errorBlock = hasError ? #"<div role="alert">Invalid email or password</div>"# : ""
        return """
            <!doctype html>
            <html lang="en">
            <head><meta charset="utf-8"><title>Sign in</title></head>
            <body>
              <h1>Sign in</h1>
              \(errorBlock)
              <form method="post" action="/login">
                <label>Email <input type="email" name="email" autocomplete="username"></label>
                <label>Password <input type="password" name="password" autocomplete="current-password"></label>
                <label><input type="checkbox" name="remember" value="1" checked> Remember me</label>
                <button type="submit">Continue</button>
              </form>
              <p>Forgot your password? <a href="/reset">Reset it</a></p>
              <iframe title="Payment" src="http://localhost:\(port)/payment-frame.html"></iframe>
            </body>
            </html>
            """
    }

    static let dashboard = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Dashboard</title></head>
        <body>
          <h1>Dashboard</h1>
          <p id="welcome">Welcome, agent@example.test</p>
          <form method="post" action="/logout">
            <button type="submit">Sign out</button>
          </form>
        </body>
        </html>
        """

    static let reset = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Reset password</title></head>
        <body>
          <h1>Reset password</h1>
          <a href="/login">Back to sign in</a>
        </body>
        </html>
        """

    static let controls = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Controls</title></head>
        <body>
          <h1>Controls</h1>
          <select aria-label="Country"><option value="kr" selected>Korea</option>\
        <option value="us">USA</option></select>
          <input type="date" aria-label="Birthday" value="2026-12-06">
          <input type="color" aria-label="Accent" value="#ff0000">
          <textarea aria-label="Notes">line1</textarea>
          <details><summary>More</summary><p>Details body</p></details>
          <button id="disabled-btn" disabled>Unavailable</button>
          <button id="reveal-btn" onclick="setTimeout(() => { const p = document.createElement('p'); \
        p.id='delayed-msg'; p.textContent='Loaded async'; document.body.appendChild(p); }, 150)">Reveal</button>
          <input id="type-box" aria-label="Type box" \
        oninput="document.getElementById('typed-log').textContent = this.value">
          <div id="typed-log"></div>
          <input id="pw-empty" type="password" aria-label="Empty secret">
          <input id="pw-filled" type="password" aria-label="Filled secret" value="topsecret">
          <div id="key-log" tabindex="0" \
        onkeydown="this.textContent = event.key + (event.shiftKey ? '+Shift' : '')">Key target</div>
        </body>
        </html>
        """

    static let spa = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>SPA</title></head>
        <body>
          <h1>SPA Home</h1>
          <button id="push-btn" onclick="history.pushState({step: 2}, '', '/spa.html?step=2'); \
        document.getElementById('status').textContent='Step 2';">Push step</button>
          <div id="status">Step 1</div>
          <a id="next-link" href="/inner.html">Next page</a>
        </body>
        </html>
        """

    static let tabs = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Tabs Home</title></head>
        <body>
          <h1>Tabs Home</h1>
          <label>Home note <input type="text" aria-label="Home note"></label>
          <a id="popup-link" href="/popup.html" target="_blank">Open popup</a>
        </body>
        </html>
        """

    static let popup = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Popup Window</title></head>
        <body>
          <h1>Popup Window</h1>
          <button id="popup-btn" onclick="this.textContent='Popup clicked'">Popup action</button>
          <button id="self-close" onclick="window.close()">Close popup</button>
        </body>
        </html>
        """
}
