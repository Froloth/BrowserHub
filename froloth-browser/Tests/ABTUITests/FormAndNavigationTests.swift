import ABCore
import ABProtocol
import ABTUI
import TerminalUI
import Testing

/// Submitting forms from the input (#3), same-page ref recovery (#3), and focus and scroll reset on
/// navigation (#4).
@Suite struct FormAndNavigationTests {
    static let wikiURL = "https://en.wikipedia.org/wiki/Main_Page"

    static func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> TerminalUI.KeyPress {
        TerminalUI.KeyPress(key: key, modifiers: modifiers)
    }

    /// A page with a search box whose ref changes when the page replaces it, as an autocomplete does.
    static func wiki(searchRef: Int, url: String = wikiURL, twins: Bool = false) -> Snapshot {
        var nodes = [
            SnapshotNode(role: "link", name: "Main page", ref: .element(1)),
            SnapshotNode(role: "searchbox", name: "Search Wikipedia", ref: .element(searchRef)),
            SnapshotNode(role: "button", name: "Search", ref: .element(searchRef + 1))
        ]
        if twins {
            nodes.append(SnapshotNode(role: "searchbox", name: "Search Wikipedia", ref: .element(searchRef + 2)))
        }
        return Snapshot(tab: "t1", url: url, title: "Wikipedia", generation: searchRef, nodes: nodes)
    }

    static func controlled(_ snapshot: Snapshot? = nil) -> BrowserTUIState {
        var state = TUIFixtures.state(.populated)
        TUIFixtures.takeControl(of: &state)
        if let snapshot { state.apply(snapshot: snapshot) }
        return state
    }

    static func open(_ state: inout BrowserTUIState, _ rowID: String, typing text: String) {
        state.focusedRowID = rowID
        _ = state.activateFocusedRow()
        state.promptText = text
    }

    // MARK: - #3 Submit

    @Test func returnFillsAFieldAndControlReturnSubmitsItsForm() {
        var state = Self.controlled()
        Self.open(&state, "@e1", typing: "ada")
        guard case .editor(let editor) = state.prompt else {
            Issue.record("no input opened")
            return
        }
        #expect(editor.role == "textbox" && !editor.submitsOnReturn)
        #expect(state.handle(Self.key(.return)) == .handled([.fill(ref: 1, text: Redacted("ada"))]))
        #expect(state.status == "sending input to @e1 [redacted]")
        Self.open(&state, "@e1", typing: "ada")
        let submitted = state.handle(Self.key(.return, .control))
        #expect(submitted == .handled([.fill(ref: 1, text: Redacted("ada")), .press(key: "Enter", ref: nil)]))
        #expect(state.status == "submitting input to @e1 [redacted]" && state.prompt == .idle)
        // `:type` takes the role from the row, and Control-Return submits after typing.
        state.prompt = .command
        state.promptText = "type @e1"
        _ = state.submitPrompt()
        state.promptText = "x"
        let typed = state.submitPrompt(submitting: true)
        #expect(typed == [.type(ref: 1, text: Redacted("x")), .press(key: "Enter", ref: nil)])
    }

    @Test func aSearchBoxSubmitsOnReturnAndAProtectedFieldNeverDoes() {
        var state = Self.controlled(Self.wiki(searchRef: 4))
        Self.open(&state, "@e4", typing: "swift")
        #expect(state.submitPrompt() == [.fill(ref: 4, text: Redacted("swift")), .press(key: "Enter", ref: nil)])
        var login = Self.controlled()
        Self.open(&login, "@e2", typing: TUIFixtures.secret)
        let sent = login.handle(Self.key(.return, .control))
        #expect(sent == .handled([.fill(ref: 2, text: Redacted(TUIFixtures.secret))]))
        #expect(!login.status.contains(TUIFixtures.secret) && login.promptText.isEmpty)
        #expect(!login.actionLog.contains { $0.text.contains(TUIFixtures.secret) })
        #expect(!"\(sent)".contains(TUIFixtures.secret))
    }

    @Test func theInputLineSaysWhatReturnDoesInEightyColumns() async {
        let cases: [(state: BrowserTUIState, hint: String)] = [
            (Self.controlled(), "⏎ fill · ^⏎ submit · esc"),
            (Self.controlled(), "⏎ send · esc cancel"),
            (Self.controlled(Self.wiki(searchRef: 4)), "⏎ submit · esc cancel")
        ]
        for (index, (base, hint)) in cases.enumerated() {
            var state = base
            Self.open(&state, ["@e1", "@e2", "@e4"][index], typing: "")
            let scene = await TUIScene.start(state, size: TerminalSize(width: 80, height: 24))
            let line = await scene.renderer.line(23)
            await scene.renderer.shutdown()
            #expect(line.hasSuffix(hint), "\(line)")
            #expect(GraphemeWidth.width(of: line) <= 80)
        }
    }

    @Test func controlReturnInTheFieldSubmitsThroughTheScene() async {
        let scene = await TUIScene.start(.humanControl, size: TUIFixtures.sizes[0])
        await scene.renderer.press(.escape)
        await scene.renderer.type("g")
        await scene.renderer.press(.return)
        await scene.renderer.type("ada")
        await scene.renderer.press(.return, modifiers: .control)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.fill(ref: 1, text: Redacted("ada")), .press(key: "Enter", ref: nil)])
        #expect(scene.store.state.prompt == .idle)
    }

    @Test func returnInASearchBoxFieldSubmits() async {
        var state = Self.controlled(Self.wiki(searchRef: 4))
        Self.open(&state, "@e4", typing: "")
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        await scene.renderer.type("swift")
        await scene.renderer.press(.return)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.fill(ref: 4, text: Redacted("swift")), .press(key: "Enter", ref: nil)])
    }

    // MARK: - #3 Same-page ref recovery

    @Test func focusAndTheOpenInputFollowAReplacedElementOnTheSamePage() {
        var state = Self.controlled(Self.wiki(searchRef: 4))
        let epoch = state.navigationEpoch
        Self.open(&state, "@e4", typing: "swi")
        state.apply(snapshot: Self.wiki(searchRef: 269, url: Self.wikiURL + "#top"))
        #expect(state.focusedRowID == "@e269")
        #expect(state.navigationEpoch == epoch)
        guard case .editor(let editor) = state.prompt else {
            Issue.record("the input closed")
            return
        }
        #expect(editor.ref == 269 && state.promptText == "swi")
        #expect(state.submitPrompt() == [.fill(ref: 269, text: Redacted("swi")), .press(key: "Enter", ref: nil)])
        // Two candidates: focus is dropped rather than guessed.
        state.apply(snapshot: Self.wiki(searchRef: 300, twins: true))
        #expect(state.focusedRowID == nil)
    }

    @Test func focusStaysOnAnElementThatIsStillThere() {
        var state = Self.controlled(Self.wiki(searchRef: 4))
        state.focusedRowID = "@e5"
        state.apply(snapshot: Self.wiki(searchRef: 4, url: Self.wikiURL + "#history"))
        #expect(state.focusedRowID == "@e5")
    }

    // MARK: - #4 Navigation

    @Test func anotherPageResetsFocusScrollAndCountsANavigation() {
        #expect(BrowserTUIState.urlWithoutFragment("https://a.example/x#y#z") == "https://a.example/x")
        #expect(BrowserTUIState.urlWithoutFragment("https://a.example/x") == "https://a.example/x")
        var state = Self.controlled(Self.wiki(searchRef: 4))
        let epoch = state.navigationEpoch
        Self.open(&state, "@e4", typing: "swi")
        state.readerScrollTop = 3
        // The `navigated` event moves the address before the snapshot of the new page arrives.
        var navigated = TUIFixtures.event(.navigated, seq: 7)
        navigated.url = "https://en.wikipedia.org/wiki/Swift"
        _ = state.apply(event: navigated)
        state.apply(snapshot: Self.wiki(searchRef: 4, url: "https://en.wikipedia.org/wiki/Swift"))
        #expect(state.navigationEpoch == epoch &+ 1)
        #expect(state.focusedRowID == nil && state.readerScrollTop == 0)
        #expect(state.prompt == .idle && state.promptText.isEmpty)
        state.apply(snapshot: Self.wiki(searchRef: 4, url: "https://en.wikipedia.org/wiki/Swift#History"))
        #expect(state.navigationEpoch == epoch &+ 1)
    }

    static func page(_ title: String, url: String, lead: Int, buttons: Int) -> Snapshot {
        let heading = SnapshotNode(role: "heading", name: title, level: 1)
        let texts = (0..<lead).map { SnapshotNode(role: "text", name: "\(title) para \($0)") }
        let refs = (1...buttons).map { SnapshotNode(role: "button", name: "\(title) \($0)", ref: .element($0)) }
        return Snapshot(tab: "t1", url: url, title: title, generation: buttons, nodes: [heading] + texts + refs)
    }

    /// A 40-row page scrolled to its row 18 (`@e16`), then another 40-row page whose refs overlap. The
    /// new page has to start at its first row with nothing focused.
    @Test func anotherPageStartsAtItsTopWithNothingFocused() async {
        var state = TUIFixtures.state(.populated)
        state.showsLogs = false
        state.apply(snapshot: Self.page("One", url: "https://a.example/one", lead: 1, buttons: 38))
        let scene = await TUIScene.start(state, size: TerminalSize(width: 80, height: 16))
        scene.store.commit { $0.focusedRowID = "@e16" }
        await scene.renderer.settle()
        let before = await scene.renderer.line(3)
        #expect(!before.contains("heading \"One\""))
        #expect(await scene.renderer.contains("▸ [e16] button \"One 16\""))
        let epoch = scene.store.state.navigationEpoch
        scene.store.commit { $0.apply(snapshot: Self.page("Two", url: "https://b.example/two", lead: 9, buttons: 30)) }
        await scene.renderer.settle()
        let top = await scene.renderer.line(3)
        await scene.renderer.shutdown()
        #expect(top.contains("heading \"Two\""), "\(top)")
        #expect(scene.store.state.focusedRowID == nil)
        #expect(scene.store.state.navigationEpoch == epoch &+ 1)
    }
}
