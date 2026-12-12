/// Fixture pages for network and console inspection, interception, and emulation.
extension FixturePages {
    static func telemetryResponse(_ path: String) -> FixtureResponse? {
        switch path {
        case "/telemetry.html":
            return FixtureResponse(body: telemetry)
        case "/api/data":
            return FixtureResponse(
                contentType: "application/json",
                headers: [("Set-Cookie", "api_session=sess-789; Path=/"), ("X-Server", "fixture")],
                body: apiData)
        default:
            return nil
        }
    }

    /// The body of `/api/data`.
    public static let apiData = #"{"ok":true}"#

    /// Logs on load; `#fetch` requests `/api/data` with credential headers, `#boom` throws.
    static let telemetry = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Telemetry lab</title></head>
        <body>
          <h1>Telemetry lab</h1>
          <button id="fetch" onclick="load()">Load data</button>
          <button id="boom" onclick="throw new Error('boom from button')">Throw</button>
          <pre id="out">idle</pre>
          <script>
            console.log('telemetry ready', 42);
            console.warn('careful');
            async function load() {
              const response = await fetch('/api/data', { headers: {
                'Authorization': 'Bearer secret-token-123', 'X-Api-Key': 'key-456', 'X-Trace': 'visible' } });
              const body = await response.text();
              document.getElementById('out').textContent = response.status + ' ' + body;
              console.error('loaded', response.status);
            }
          </script>
        </body>
        </html>
        """
}
