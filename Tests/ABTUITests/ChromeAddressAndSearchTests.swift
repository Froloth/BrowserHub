import ABCore
import ABProtocol
@testable import ABTUI
import TerminalUI
import Testing

/// Pages and states the address, search and find-in-page tests start from.
private enum Chrome {
    static let wide = TerminalSize(width: 120, height: 40)
    static let guideURL = "https://shop.example/guide"

    /// A reader state on the login page, with control held here and `query` found on it.
    static func searched(_ query: String = "sign") -> BrowserTUIState {
        var state = TUIFixtures.state(.reader)
        TUIFixtures.takeControl(of: &state)
        _ = state.search(query)
        return state
    }

    static func snapshot(url: String, headings: [String]) -> Snapshot {
        Snapshot(
            tab: "t1", url: url, title: "Page", generation: 4,
            nodes: [
                SnapshotNode(
                    role: "main", children: headings.map { SnapshotNode(role: "heading", name: $0, level: 2) })
            ])
    }

    static func search(_ query: String) throws -> PageURL {
        try #require(OmniboxResolver.searchURL(for: query))
    }
}

/// #13: find in page belongs to one page of one tab.
@Suite struct FindStateLifetimeTests {

    @Test func navigatingToAnotherPageClearsTheSearch() {
        var state = Chrome.searched()
        #expect(state.searchQuery == "sign" && !state.searchMatches.isEmpty && state.searchCursor != nil)
        state.apply(snapshot: Chrome.snapshot(url: Chrome.guideURL, headings: ["Sign up later"]))
        #expect(state.searchQuery.isEmpty)
        #expect(state.searchMatches.isEmpty)
        #expect(state.searchCursor == nil)
        // `n` asks for a new search instead of stepping through matches of the page that is gone.
        _ = state.stepMatch(1)
        #expect(state.status == "press / to find text on the page")
    }

    @Test func switchingToAnotherTabOnTheSameURLClearsTheSearch() {
        var state = Chrome.searched()
        let sameURL = [
            TabInfo(id: .first, url: TUIFixtures.loginURL, title: "Sign in", active: false),
            TabInfo(id: TUIFixtures.tab(2), url: TUIFixtures.loginURL, title: "Sign in", active: true)
        ]
        var reading = TUIReading()
        reading.tabs = sameURL
        reading.snapshot = TUIFixtures.loginSnapshot()
        state.apply(reading: reading)
        #expect(state.activeTab?.id == TUIFixtures.tab(2))
        #expect(state.searchQuery.isEmpty && state.searchMatches.isEmpty && state.searchCursor == nil)
    }

    @Test func theSameTabListKeepsTheSearch() {
        var state = Chrome.searched()
        state.apply(tabs: TUIFixtures.tabs())
        #expect(state.searchQuery == "sign" && !state.searchMatches.isEmpty)
    }

    @Test func theSamePageKeepsTheQueryAndFindsItsMatchesAgain() {
        var state = Chrome.searched("sign")
        let before = state.searchMatches.count
        // A jump to an anchor, with a new section that matches as well.
        var changed = TUIFixtures.loginSnapshot()
        changed.url = TUIFixtures.loginURL + "#help"
        changed.nodes.append(SnapshotNode(role: "heading", name: "Sign-in help", level: 2))
        state.apply(snapshot: changed)
        #expect(state.searchQuery == "sign")
        #expect(state.searchMatches.count == before + 1)
    }
}

/// #14: the address bar reads like a web browser's and opens `:open ` when clicked.
@Suite struct AddressBarTests {

    @Test func aClickOnTheAddressOpensTheOpenCommandAndSendsNothing() async {
        let scene = await TUIScene.start(TUIFixtures.state(.humanControl), size: Chrome.wide)
        await scene.renderer.press(.escape)
        await scene.renderer.click(x: 12, y: 1)
        let prompt = await scene.renderer.line(39)
        await scene.renderer.shutdown()
        #expect(scene.store.state.prompt == .command)
        #expect(scene.store.state.promptText == "open ")
        #expect(prompt == ":open")
        #expect(scene.recorder.intents.isEmpty)
    }

    @Test func openingTheAddressBarForgetsAnOpenInput() {
        var state = TUIFixtures.state(.humanControl)
        state.promptText = TUIFixtures.secret
        state.openAddressBar()
        #expect(state.prompt == .command && state.promptText == "open ")
    }

    @Test func theAddressShowsHangulAndKeepsControlsEscaped() async {
        let raw = "https://ko.wikipedia.org/wiki/%EC%9B%B9_%EB%B8%8C%EB%9D%BC%EC%9A%B0%EC%A0%80"
        #expect(URLBar.displayAddress(for: raw) == "https://ko.wikipedia.org/wiki/웹_브라우저")
        let cases = [
            // Line feed and escape stay escaped: they could break the line or drive the terminal.
            ("https://a.test/x%0Ay%1B[2J", "https://a.test/x%0Ay%1B[2J"),
            // ASCII escapes keep their meaning in the address.
            ("https://a.test/a%2Fb?q=%41%20%25", "https://a.test/a%2Fb?q=%41%20%25"),
            // A C1 control (CSI) and a right-to-left override stay escaped.
            ("https://a.test/%C2%9B31m%E2%80%AE", "https://a.test/%C2%9B31m%E2%80%AE"),
            // A cut or an invalid sequence stays as it was.
            ("https://a.test/%EC%9B", "https://a.test/%EC%9B"), ("https://a.test/%C0%AF", "https://a.test/%C0%AF"),
            ("https://a.test/caf%c3%a9", "https://a.test/café"), ("", "about:blank")
        ]
        for (escaped, shown) in cases {
            #expect(URLBar.displayAddress(for: escaped) == shown)
        }
        var state = TUIFixtures.state(.humanControl)
        state.url = raw
        let scene = await TUIScene.start(state, size: Chrome.wide)
        let bar = await scene.renderer.line(1)
        await scene.renderer.shutdown()
        #expect(bar.contains("wiki/웹_브라우저"))
        #expect(scene.store.state.url == raw)
    }

    @Test func thePromptHintsNameTheOpenKeyAndFitTheirWidth() {
        for mode in [BrowserTUIMode.semantic, .reader] {
            let compact = PromptBar.hints(for: mode, width: 80)
            let wide = PromptBar.hints(for: mode, width: 132)
            #expect(compact.contains("o url") && wide.contains("o url"))
            #expect(GraphemeWidth.width(of: compact) <= 80)
            #expect(GraphemeWidth.width(of: wide) <= 132 && GraphemeWidth.width(of: wide) <= 100)
            for bar in [compact, wide] {
                #expect(bar.contains("l logs") && bar.contains("? help") && bar.hasSuffix("q quit"))
            }
        }
    }
}

/// #15: `o` and `:open` take an address or a search, as an omnibox does.
@Suite struct OmniboxTests {

    @Test func addressesOpenDirectly() throws {
        let cases = [
            ("https://example.com/a?b=1", "https://example.com/a?b=1"), ("http://example.com", "http://example.com"),
            ("about:blank", "about:blank"), ("localhost", "http://localhost"),
            ("localhost:8080/app", "http://localhost:8080/app"), ("127.0.0.1:3000/x", "http://127.0.0.1:3000/x"),
            ("example.org", "https://example.org"), ("  ko.wikipedia.org/wiki/Swift ", "https://ko.wikipedia.org/wiki/Swift")
        ]
        for (typed, expected) in cases {
            #expect(OmniboxResolver.resolve(typed) == .url(try PageURL(parsing: expected)), "\(typed)")
        }
    }

    @Test func wordsAreSearchedForEncoded() throws {
        let expected = try PageURL(parsing: "https://duckduckgo.com/?q=swift%20concurrency%20guide")
        #expect(OmniboxResolver.resolve("swift concurrency guide") == .search(expected))
        #expect(OmniboxResolver.resolve("swift") == .search(try PageURL(parsing: "https://duckduckgo.com/?q=swift")))
        #expect(OmniboxResolver.resolve("3.14") == .search(try Chrome.search("3.14")))
        let korean = try Chrome.search("스위프트 a&b=c#d")
        #expect(korean.rawValue == "https://duckduckgo.com/?q=%EC%8A%A4%EC%9C%84%ED%94%84%ED%8A%B8%20a%26b%3Dc%23d")
        let custom = OmniboxResolver.resolve("swift", searchTemplate: "https://search.example/find?q=%s&lang=en")
        #expect(custom == .search(try PageURL(parsing: "https://search.example/find?q=swift&lang=en")))
        let parsed = TUICommandLine.parse("open swift concurrency guide", rows: [])
        #expect(parsed == .intent(.navigate(expected)))
    }

    @Test func otherSchemesAreRefusedAndNeverSearched() {
        for typed in ["javascript:alert(1)", "file:///etc/passwd", "ftp://example.com", "data:text/html,hi", "  "] {
            guard case .invalid(let message) = OmniboxResolver.resolve(typed) else {
                Issue.record("\(typed) was not refused")
                continue
            }
            #expect(!message.isEmpty)
            guard case .failure = TUICommandLine.parse("open \(typed)", rows: []) else {
                Issue.record("open \(typed) was not refused")
                continue
            }
        }
    }

    @Test func theOpenKeySearchesWithTheTemplateOfTheState() throws {
        var state = TUIFixtures.state(.populated)
        TUIFixtures.takeControl(of: &state)
        state.searchTemplate = "https://search.example/?q=%s"
        _ = state.handle(TerminalUI.KeyPress(key: .character("o")))
        #expect(state.prompt == .command && state.promptText == "open ")
        state.promptText += "swift concurrency"
        let sent = state.submitPrompt()
        #expect(sent == [.navigate(try PageURL(parsing: "https://search.example/?q=swift%20concurrency"))])
    }

    @Test func theSearchTemplateOfTheEnvironmentIsChecked() throws {
        let name = OmniboxResolver.searchTemplateVariable
        #expect(try OmniboxResolver.searchTemplate(environment: [:]) == OmniboxResolver.defaultSearchTemplate)
        let custom = "https://search.example/?q=%s"
        #expect(try OmniboxResolver.searchTemplate(environment: [name: custom]) == custom)
        for bad in ["https://search.example/?q=", "javascript:%s", "https://a.test/?q=%s&r=%s"] {
            #expect(throws: ABError.self) { try OmniboxResolver.searchTemplate(environment: [name: bad]) }
        }
    }

    @Test func aSearchOnABlockedHostFailsThePolicyOfTheSession() throws {
        let url = try Chrome.search("swift concurrency")
        // `control.humanInput` checks `params.url` against the session policy before the page is touched.
        let params = try #require(BrowserTUIIntent.navigate(url).humanInput(session: .default, owner: .cli))
        #expect(params.url == url)
        for config in [PolicyConfig(denyDomains: ["duckduckgo.com"]), PolicyConfig(allowDomains: ["example.com"])] {
            let engine = try PolicyEngine(config)
            do {
                try engine.checkNavigation(to: url.rawValue)
                Issue.record("\(url) was not blocked")
            } catch {
                #expect(error.code == .policyBlocked)
            }
        }
        try PolicyEngine(PolicyConfig(allowDomains: ["duckduckgo.com"])).checkNavigation(to: url.rawValue)
    }
}
