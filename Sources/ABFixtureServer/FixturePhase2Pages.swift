/// Fixture pages for JavaScript dialogs, navigation policy, and redirects.
extension FixturePages {
    static func phase2Response(_ request: FixtureRequest) -> FixtureResponse? {
        guard request.method == "GET" else { return nil }
        switch request.path {
        case "/dialogs.html":
            return FixtureResponse(body: dialogs)
        case "/dialog-onload.html":
            return FixtureResponse(body: dialogOnLoad)
        case "/redirect":
            // `/redirect?to=<absolute URL>` answers 302 to that URL.
            let target = queryParameters(request.query)["to"] ?? "/inner.html"
            return FixtureResponse(status: 302, headers: [("Location", target)], body: "")
        default:
            return nil
        }
    }

    /// Buttons that open each kind of dialog and write what the dialog returned to `#out`.
    static let dialogs = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Dialogs</title></head>
        <body>
          <h1>Dialogs</h1>
          <button id="alert" onclick="alert('Hello from alert'); \
        document.getElementById('out').textContent = 'alert:done'">Alert</button>
          <button id="confirm" onclick="document.getElementById('out').textContent = \
        'confirm:' + confirm('Proceed?')">Confirm</button>
          <button id="prompt" onclick="document.getElementById('out').textContent = \
        'prompt:' + prompt('Your name?', 'Grace')">Prompt</button>
          <button id="confirm-leave" onclick="if (confirm('Leave this page?')) location.href = '/inner.html'">\
        Confirm and leave</button>
          <div id="out" role="status">idle</div>
        </body>
        </html>
        """

    /// A page whose inline script opens an alert while the document loads.
    static let dialogOnLoad = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Onload dialog</title></head>
        <body>
          <h1>Onload dialog</h1>
          <script>alert('Loaded\\u0007 with a bell');</script>
          <p id="after">After the alert</p>
        </body>
        </html>
        """
}
