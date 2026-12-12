/// Fixture pages that carry the markers of a challenge gate, for gate detection tests.
///
/// These pages only mark a gate. They hold no puzzle, no widget and nothing that could be answered:
/// a test passes when the agent is paused with `human_required`, never by getting past the page.
public enum FixtureGatePages {
    /// The fixture routes with the gate pages in front.
    public static func handle(_ request: FixtureRequest) -> FixtureResponse? {
        if request.method == "GET", let body = pages[request.path] {
            return FixtureResponse(body: body)
        }
        return FixturePages.handle(request)
    }

    private static let pages: [String: String] = [
        "/gate.html": page(title: "Security check", marker: "captcha", heading: "Checking your browser"),
        "/gate-auth.html": page(title: "Sign in to continue", marker: "auth", heading: "A person must sign in"),
        "/gate-interstitial.html": interstitial
    ]

    /// A page whose only gate signal is the `data-ab-gate` marker.
    private static func page(title: String, marker: String, heading: String) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>\(title)</title></head>
        <body>
          <main data-ab-gate="\(marker)">
            <h1>\(heading)</h1>
            <p>This fixture marks a gate. Only a person may continue from here.</p>
            <a id="away" href="/controls.html">Leave this page</a>
          </main>
        </body>
        </html>
        """
    }

    /// A page that looks like an anti-bot interstitial by its title and heading, without a marker.
    private static let interstitial = """
        <!doctype html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Just a moment...</title></head>
        <body>
          <h1>Verify you are human</h1>
          <p>This fixture imitates the text of an interstitial. It contains no challenge.</p>
        </body>
        </html>
        """
}
