import ABChromium
import ABCore
import ABFixtureServer
import Foundation
import Testing

/// The pure gate classifier. No browser runs here.
@Suite struct GateDetectorTests {
    private static func classify(_ evidence: GateEvidence) -> GateInfo? {
        GateDetector.classify(evidence, tab: .first)
    }

    @Test func ordinaryPagesAreNotGates() {
        let pages = [
            GateEvidence(),
            GateEvidence(title: "Sign in", url: "https://example.test/login", labels: ["Sign in", "Email", "Password"]),
            GateEvidence(title: "Just a moment please", url: "https://example.test/"),
            GateEvidence(
                title: "Docs", url: "https://example.test/",
                frameURLs: ["https://www.youtube.com/embed/x", "https://example.test/inner.html", "about:blank"]),
            // The invisible badges many pages load are not a challenge in front of the content.
            GateEvidence(frameURLs: ["https://www.google.com/recaptcha/api2/anchor?k=key&size=invisible"]),
            GateEvidence(frameURLs: ["https://www.google.com/recaptcha/api2/bframe?k=key"]),
            GateEvidence(frameURLs: ["https://newassets.hcaptcha.com/captcha/v1/x/static/hcaptcha.html#size=invisible"]),
            // A host that only looks like a challenge host.
            GateEvidence(url: "https://challenges.cloudflare.com.evil.test/"),
            GateEvidence(frameURLs: ["https://evil.test/?next=challenges.cloudflare.com"]),
            GateEvidence(frameURLs: ["https://nothcaptcha.com/widget"])
        ]
        for page in pages {
            #expect(Self.classify(page) == nil, "\(page)")
        }
    }

    @Test func markersTitlesTextsAndChallengeFramesAreCaptchaGates() {
        let cases: [(GateEvidence, String)] = [
            (GateEvidence(markers: ["captcha"]), "data-ab-gate"),
            (GateEvidence(markers: ["anything-else"]), "data-ab-gate"),
            (GateEvidence(title: "Just a moment..."), "title:just-a-moment"),
            (GateEvidence(title: "  JUST A MOMENT…  "), "title:just-a-moment"),
            (GateEvidence(title: "Attention", labels: ["Verify you are human"]), "text:verify-you-are-human"),
            (GateEvidence(title: "Verify You Are Human - Site"), "text:verify-you-are-human"),
            (GateEvidence(url: "https://challenges.cloudflare.com/cdn-cgi/x"), "url:challenges.cloudflare.com"),
            (GateEvidence(frameURLs: ["https://ok.test/", "https://challenges.cloudflare.com:443/turnstile/v0/"]),
             "frame:challenges.cloudflare.com"),
            (GateEvidence(frameURLs: ["https://www.google.com/recaptcha/api2/anchor?ar=1&k=key&size=normal"]),
             "frame:recaptcha"),
            (GateEvidence(frameURLs: ["https://www.recaptcha.net/recaptcha/enterprise/anchor?k=key"]),
             "frame:recaptcha"),
            (GateEvidence(frameURLs: ["https://newassets.hcaptcha.com/captcha/v1/x/static/hcaptcha.html#frame=checkbox"]),
             "frame:hcaptcha")
        ]
        for (evidence, marker) in cases {
            #expect(Self.classify(evidence) == GateInfo(kind: .captcha, marker: marker, tab: .first), "\(marker)")
        }
    }

    @Test func anAuthMarkerIsAnAuthGateAndTheMarkerWinsOverOtherSignals() {
        #expect(Self.classify(GateEvidence(markers: ["auth"]))?.kind == .auth)
        #expect(Self.classify(GateEvidence(markers: ["AUTH", "captcha"]))?.kind == .auth)
        let both = GateEvidence(title: "Just a moment...", markers: ["auth"])
        #expect(Self.classify(both) == GateInfo(kind: .auth, marker: "data-ab-gate", tab: .first))
        #expect(GateDetector.classify(GateEvidence(markers: ["captcha"]))?.tab == nil)
    }

    @Test func theFixtureGatePagesOnlyMarkAGate() throws {
        let gate = try #require(FixtureGatePages.handle(
            FixtureRequest(method: "GET", uri: "/gate.html", path: "/gate.html", port: 1)))
        #expect(gate.body.contains(#"data-ab-gate="captcha""#))
        // Nothing to answer: no form control, no script, no frame.
        for element in ["<input", "<button", "<script", "<iframe", "<form"] {
            #expect(!gate.body.contains(element), "\(element)")
        }
        let login = FixtureGatePages.handle(FixtureRequest(method: "GET", uri: "/login", path: "/login", port: 1))
        #expect(login?.body.contains("data-ab-gate") == false)
    }
}

/// Gate detection and ref clearing against a real browser and the local fixture pages.
@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct GateDetectionIntegrationTests {
    @Test func theGateFixturesAreDetectedAndOrdinaryPagesAreNot() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            let page = try await browser.activePage()
            // A page that was never attached cannot be read, and is no gate.
            #expect(await page.detectGate() == nil)

            _ = try await page.open(try PageURL(parsing: server.url("/gate.html")))
            #expect(await page.detectGate() == GateInfo(kind: .captcha, marker: "data-ab-gate", tab: page.tabID))

            _ = try await page.open(try PageURL(parsing: server.url("/gate-auth.html")))
            #expect(await page.detectGate() == GateInfo(kind: .auth, marker: "data-ab-gate", tab: page.tabID))

            _ = try await page.open(try PageURL(parsing: server.url("/gate-interstitial.html")))
            #expect(await page.detectGate()?.marker == "title:just-a-moment")

            for ordinary in ["/login", "/controls.html", "/frames.html"] {
                _ = try await page.open(try PageURL(parsing: server.url(ordinary)))
                #expect(await page.detectGate() == nil, "\(ordinary)")
            }
        }
    }

    @Test func detectionOnlyReadsThePage() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            let page = try await browser.activePage()
            let opened = try await page.open(try PageURL(parsing: server.url("/gate.html")))
            let before = try await page.eval(expression: "document.documentElement.outerHTML")
            for _ in 0..<3 {
                #expect(await page.detectGate() != nil)
            }
            let after = try await page.eval(expression: "document.documentElement.outerHTML")
            // Still the same document at the same place, with nothing in it changed.
            #expect(after.value == before.value)
            #expect(after.url == opened.url)
            #expect(after.generation == opened.generation)
        }
    }

    @Test func clearingRefsMakesEarlierRefsStaleOnEveryTab() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            let first = try await browser.activePage()
            _ = try await first.open(try PageURL(parsing: server.url("/login")))
            let firstSnapshot = try await first.snapshot(mode: .interactive)
            let second = try await browser.tabs.newTab(url: try PageURL(parsing: server.url("/controls.html")))
            let secondPage = try await browser.tabs.page(for: second.tab.id)
            let secondSnapshot = try await secondPage.snapshot(mode: .interactive)
            #expect(firstSnapshot.nodes.contains { $0.ref != nil } || !firstSnapshot.nodes.isEmpty)

            #expect(await browser.tabs.clearAllRefs() == 2)

            for (page, snapshot) in [(first, firstSnapshot), (secondPage, secondSnapshot)] {
                let stale = await #expect(throws: ABError.self) {
                    try await page.click(target: .elementRef(1), timeout: .seconds(5))
                }
                #expect(stale?.code == .staleRef)
                let pinned = await #expect(throws: ABError.self) {
                    try await page.click(
                        target: .elementRef(1), expectedGeneration: snapshot.generation, timeout: .seconds(5))
                }
                #expect(pinned?.code == .staleRef)
                // A new snapshot belongs to a new generation and its refs work again.
                let fresh = try await page.snapshot(mode: .interactive)
                #expect(fresh.generation == snapshot.generation + 1)
                #expect(fresh.url == snapshot.url)
            }
            #expect(await browser.tabs.activeURL() == secondSnapshot.url)
        }
    }
}
