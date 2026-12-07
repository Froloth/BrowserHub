/// Fixture pages for JavaScript dialogs, redirects, cookies, Web Storage, uploads, downloads, and PDF export.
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
            return transferResponse(request.path)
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

    private static func transferResponse(_ path: String) -> FixtureResponse? {
        switch path {
        case "/state.html":
            return FixtureResponse(
                headers: [("Set-Cookie", "server_token=srv-secret-42; Path=/; HttpOnly; SameSite=Lax")], body: state)
        case "/upload.html":
            return FixtureResponse(body: upload)
        case "/upload-frame.html":
            return FixtureResponse(body: uploadFrame)
        case "/downloads.html":
            return FixtureResponse(body: downloads)
        case "/download/report.txt":
            return FixtureResponse(
                contentType: "text/plain; charset=utf-8",
                headers: [("Content-Disposition", "attachment; filename=\"report.txt\"")],
                body: reportText)
        default:
            return telemetryResponse(path)
        }
    }

    /// The body of `/download/report.txt`.
    public static let reportText = "quarterly numbers: 42\n"

    /// Sets an HttpOnly cookie and shows the page's localStorage and sessionStorage.
    static let state = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>State lab</title></head>
        <body>
          <h1>State lab</h1>
          <p id="cookies"></p>
          <button id="show" onclick="document.getElementById('cookies').textContent = document.cookie">\
        Show cookies</button>
        </body>
        </html>
        """

    /// File inputs in the document (multiple and single), in a closed shadow root, and in a same-site frame.
    static let upload = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Upload lab</title></head>
        <body>
          <h1>Upload lab</h1>
          <label>Documents <input type="file" id="docs" multiple></label>
          <label>Avatar <input type="file" id="avatar"></label>
          <p id="docs-out">none</p>
          <div id="host"></div>
          <iframe title="Upload frame" src="/upload-frame.html"></iframe>
          <script>
            const show = (input, out) => input.addEventListener('change', () => {
              out.textContent = Array.from(input.files).map(f => f.name + ':' + f.size).join(',');
            });
            show(document.getElementById('docs'), document.getElementById('docs-out'));
            const root = document.getElementById('host').attachShadow({ mode: 'closed' });
            root.innerHTML = '<label>Shadow file <input type="file" id="shadow-file"></label><p>none</p>';
            show(root.getElementById('shadow-file'), root.querySelector('p'));
            window.shadowOut = () => root.querySelector('p').textContent;
          </script>
        </body>
        </html>
        """

    static let uploadFrame = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Upload frame</title></head>
        <body>
          <label>Framed file <input type="file" id="framed-file"></label>
          <p id="framed-out">none</p>
          <script>
            const input = document.getElementById('framed-file');
            input.addEventListener('change', () => {
              document.getElementById('framed-out').textContent = Array.from(input.files).map(f => f.name).join(',');
            });
          </script>
        </body>
        </html>
        """

    static let downloads = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Downloads</title></head>
        <body>
          <h1>Downloads</h1>
          <a id="report" href="/download/report.txt">Download report</a>
        </body>
        </html>
        """
}
