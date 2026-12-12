import ABCore
import ABProtocol
import ABTUI
import TerminalUI
import Testing

/// The reader view, `/` find in page with `n` and `N`, `f` link hints, the log column and the view keys.
@Suite struct ReaderAndSearchTests {
    static func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> TerminalUI.KeyPress {
        TerminalUI.KeyPress(key: key, modifiers: modifiers)
    }

    static func text(_ name: String) -> SnapshotNode {
        SnapshotNode(role: "text", name: name)
    }

    /// A page as a `full` snapshot shows it: prose with an inline link, lists, a table, a callout, an
    /// image and a sign-in form whose password field holds a value the snapshot must never show.
    static func article() -> Snapshot {
        let password = SnapshotNode(
            role: "textbox", name: "Password", value: TUIFixtures.secret,
            states: [TreeRow.protectedState, TreeRow.filledState], ref: .element(4))
        let nodes = [
            SnapshotNode(role: "heading", name: "Sign in", level: 1),
            SnapshotNode(role: "paragraph", children: [
                text("Welcome back. Please"), SnapshotNode(role: "link", name: "read the terms", ref: .element(1)),
                text("before you continue with this form, which takes a minute or two to fill in.")
            ]),
            SnapshotNode(role: "list", children: [
                text("First item"),
                SnapshotNode(role: "listitem", children: [
                    text("Second"), SnapshotNode(role: "link", name: "link", ref: .element(2)),
                    SnapshotNode(role: "list", children: [text("Nested")])
                ])
            ]),
            SnapshotNode(role: "table", children: [
                SnapshotNode(role: "row", children: [
                    SnapshotNode(role: "columnheader", name: "Name"), SnapshotNode(role: "columnheader", name: "Qty")
                ]),
                SnapshotNode(role: "row", children: [
                    SnapshotNode(role: "cell", name: "Apple"), SnapshotNode(role: "cell", name: "3")
                ])
            ]),
            SnapshotNode(role: "alert", children: [text("Invalid email or password")]),
            SnapshotNode(role: "image", name: "Company logo"),
            SnapshotNode(role: "form", children: [
                SnapshotNode(role: "textbox", name: "Email", value: "ada@example.test", ref: .element(3)), password,
                SnapshotNode(role: "checkbox", name: "Remember me", states: ["checked"], ref: .element(5)),
                SnapshotNode(role: "button", name: "Continue", ref: .element(6))
            ]),
            SnapshotNode(role: "paragraph", children: [
                text("Forgot your password?"), SnapshotNode(role: "link", name: "Reset it", ref: .element(7))
            ])
        ]
        return Snapshot(tab: "t1", url: "https://shop.example/article", title: "Article", generation: 5, nodes: nodes)
    }

    static func readerState(_ snapshot: Snapshot = article(), lease: Bool = true) -> BrowserTUIState {
        var state = TUIFixtures.state(.populated)
        if lease { TUIFixtures.takeControl(of: &state) }
        _ = state.admit(.setMode(.reader))
        state.apply(snapshot: snapshot)
        return state
    }

    // MARK: - Reader document

    @Test func aFullSnapshotBecomesReadableBlocks() {
        let document = ReaderDocument(snapshot: Self.article())
        #expect(document.blocks.map(\.text) == [
            "Sign in",
            "Welcome back. Please read the terms [e1] before you continue with this form, which takes a minute or "
                + "two to fill in.",
            "First item", "Second link [e2]", "Nested", "│ Name │ Qty │", "│ Apple │ 3 │",
            "Invalid email or password", "[image: Company logo]",
            "[e3] Email: ada@example.test", "[e4] Password: ••••", "[x] [e5] Remember me", "[ Continue · e6 ]",
            "Forgot your password? Reset it [e7]"
        ])
        #expect(document.blocks.map(\.kind).prefix(5) == [
            .heading(level: 1), .prose, .listItem(depth: 0), .listItem(depth: 0), .listItem(depth: 1)
        ])
        #expect(document.blocks[1].refs == [1])
        #expect(document.blocks[13].refs == [7])
        #expect(document.blocks.allSatisfy { !$0.text.contains(TUIFixtures.secret) })
        let empty = SnapshotNode(role: "textbox", name: "Code", states: [TreeRow.protectedState], ref: .element(9))
        let unfilled = ReaderDocument(
            snapshot: Snapshot(tab: "t1", url: "", title: "", generation: 1, nodes: [empty]))
        #expect(unfilled.blocks.map(\.text) == ["[e9] Code: ________"])
    }

    @Test func linesWrapToTheReadingMeasure() {
        #expect(ReaderDocument.measure(for: 120) == 72)
        #expect(ReaderDocument.measure(for: 40) == 36)
        #expect(ReaderDocument.measure(for: 10) == 24)
        let rows = ReaderDocument(snapshot: Self.article()).rows(width: 40)
        #expect(rows.allSatisfy { GraphemeWidth.width(of: $0.text) <= 36 })
        #expect(rows.first?.text == "# Sign in")
        #expect(rows.map(\.text).contains("• First item"))
        #expect(rows.map(\.text).contains("  • Nested"))
        #expect(rows.map(\.text).contains("▌ [Alert] Invalid email or password"))
        // A blank line sets a paragraph apart; the lines of one paragraph share its block.
        let prose = rows.filter { $0.blockID == "b1" }
        #expect(prose.count >= 3)
        #expect(rows[1].text.isEmpty && rows[1].blockID.isEmpty)
        #expect(prose.filter { !$0.refs.isEmpty }.map(\.refs) == [[1]])
        #expect(prose.first { $0.refs == [1] }?.text.contains("[e1]") == true)
        #expect(ReaderDocument.rowID(showing: 6, in: rows) == "b12")
        #expect(rows.first { $0.id == "b12" }?.style == .control)
        var text = Snapshot(tab: "t1", url: "", title: "", generation: 1, nodes: [])
        text.markdown = "# Title\n\nSome text\n- item\n  - nested"
        let markdown = ReaderDocument(snapshot: text)
        #expect(markdown.blocks.map(\.kind) == [.heading(level: 1), .prose, .listItem(depth: 0), .listItem(depth: 1)])
    }

    @Test(arguments: TUIFixtures.sizes)
    func theReaderPaneShowsThePageAndActsOnItsElements(_ size: TerminalSize) async {
        // The logo as one line, so the form fits 24 lines; the 8-line image slot is in HybridReaderImageTests.
        let scene = await TUIScene.start(Self.readerState().withImageMode(.off), size: size)
        let text = await scene.renderer.text
        #expect(text.contains("┌─ Page (reader) "))
        #expect(text.contains("# Sign in"))
        #expect(text.contains("[e3] Email: ada@example.test"))
        #expect(text.contains("[e4] Password: ••••"))
        #expect(text.contains("[x] [e5] Remember me"))
        #expect(!text.contains(TUIFixtures.secret))
        // In the reader, Tab and Shift-Tab move focus between elements; the arrows scroll the page.
        for _ in 0..<6 { await scene.renderer.press(.tab) }
        #expect(await scene.renderer.text.contains("▸ [ Continue · e6 ]"))
        await scene.renderer.press(.return)
        await scene.renderer.press(.backtab)
        await scene.renderer.press(.tab, modifiers: .shift)
        await scene.renderer.press(.return)
        let prompt = await scene.renderer.line(size.height - 1)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.click(ref: 6)])
        #expect(prompt.hasPrefix("fill @e4 textbox \"Password\" ▸"))
    }

    @Test func theReaderNeedsTheLeaseToAct() {
        var state = Self.readerState(lease: false)
        state.focusedRowID = "@e7"
        #expect(state.activateFocusedRow().isEmpty)
        #expect(state.status == BrowserTUIState.takeoverHint)
    }

    // MARK: - Views

    @Test func viewKeysMoveBetweenSemanticReaderAndPixel() {
        var state = TUIFixtures.state(.humanControl)
        state.cancelPrompt()
        #expect(state.handle(Self.key(.character("v"))) == .handled([.setMode(.reader)]))
        #expect(state.handle(Self.key(.character("p"))) == .handled([.setMode(.pixel)]))
        #expect(state.handle(Self.key(.character("p"))) == .handled([.setMode(.reader)]))
        #expect(state.handle(Self.key(.character("v"))) == .handled([.setMode(.semantic)]))
        _ = state.admit(.setMode(.pixel))
        #expect(state.handle(Self.key(.character("v"))) == .handled([.setMode(.reader)]))
        #expect(TUICommandLine.parse("reader", rows: []) == .intent(.setMode(.reader)))
        #expect(TUIRequests.snapshot(session: .default, mode: .reader).mode == .full)
        #expect(TUIRequests.snapshot(session: .default, mode: .semantic).mode == .interactive)
        #expect(TUIRequests.snapshot(session: .default, mode: .reader).maxTokens == TUIRequests.snapshotTokenBudget)
    }

    @Test func lHidesAndShowsTheLogs() async {
        let scene = await TUIScene.start(.populated, size: TUIFixtures.sizes[0])
        #expect(await scene.renderer.text.contains("Action log"))
        await scene.renderer.type("l")
        let hidden = await scene.renderer.text
        await scene.renderer.type(":logs")
        await scene.renderer.press(.return)
        let shown = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(!hidden.contains("Action log") && hidden.contains("logs hidden · l shows them"))
        #expect(shown.contains("Action log"))
        let narrow = await TUIScene.start(.populated, size: TerminalSize(width: 60, height: 20))
        let squeezed = await narrow.renderer.text
        await narrow.renderer.shutdown()
        #expect(!squeezed.contains("Action log") && squeezed.contains("[e1] textbox"))
    }

    // MARK: - Find in page

    @Test func slashFindsTextAndNSteps() {
        var state = TUIFixtures.state(.populated)
        #expect(state.handle(Self.key(.character("/"))) == .handled())
        #expect(state.prompt == .search)
        state.promptText = "PASS"
        #expect(state.handle(Self.key(.return)) == .handled())
        #expect(state.prompt == .idle)
        #expect(state.searchMatches == ["@e2", "@e5"])
        #expect(state.focusedRowID == "@e2")
        #expect(state.status == "match 1/2 for \"PASS\" · n next, N prev")
        _ = state.handle(Self.key(.character("n")))
        #expect(state.focusedRowID == "@e5" && state.status.hasPrefix("match 2/2"))
        _ = state.handle(Self.key(.character("n")))
        #expect(state.focusedRowID == "@e2" && state.status.hasPrefix("match 1/2"))
        _ = state.handle(Self.key(.character("N"), .shift))
        #expect(state.searchCursor == "@e5" && state.status.hasPrefix("match 2/2"))
        #expect(state.search("zzz").isEmpty)
        #expect(state.searchMatches.isEmpty && state.searchCursor == nil)
        #expect(state.status == "no matches for \"zzz\"")
        _ = state.handle(Self.key(.character("n")))
        #expect(state.status == "no matches for \"zzz\"")
        var fresh = TUIFixtures.state(.populated)
        _ = fresh.handle(Self.key(.character("n")))
        #expect(fresh.status == "press / to find text on the page")
    }

    @Test func findWorksInTheReaderAndFromTheCommandLine() async {
        var state = Self.readerState()
        #expect(TUICommandLine.parse("find reset it", rows: []) == .find("reset it"))
        state.prompt = .command
        state.promptText = "find reset"
        _ = state.submitPrompt()
        #expect(state.searchMatches == ["b13"])
        #expect(state.focusedRowID == "@e7")
        #expect(state.status == "match 1/1 for \"reset\" · n next, N prev")
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("▸ Forgot your password? Reset it [e7]"))
        // A new snapshot of the same page keeps the matches; another view drops them.
        state.apply(snapshot: Self.article())
        #expect(state.searchMatches == ["b13"])
        _ = state.admit(.setMode(.semantic))
        #expect(state.searchMatches.isEmpty && state.searchQuery == "reset")
    }

    @Test func matchesAreMarkedWithoutColor() async {
        var state = TUIFixtures.state(.populated)
        _ = state.search("password")
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("▸   [e2] textbox \"Password\""))
        #expect(text.contains("•   [e5] link \"Forgot password?\""))
    }

    // MARK: - Link hints

    @Test func hintCodesHaveOneLengthAndNoCodeStartsAnother() {
        #expect(BrowserTUIState.hintCodes(count: 0).isEmpty)
        #expect(BrowserTUIState.hintCodes(count: 9) == ["a", "s", "d", "f", "g", "h", "j", "k", "l"])
        let ten = BrowserTUIState.hintCodes(count: 10)
        #expect(ten.prefix(3) == ["aa", "as", "ad"] && ten.last == "sa")
        let many = BrowserTUIState.hintCodes(count: 82)
        #expect(Set(many).count == 82 && many.allSatisfy { $0.count == 3 })
    }

    @Test(arguments: TUIFixtures.sizes)
    func fShowsHintsAndALetterFollowsOne(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.humanControl, size: size)
        await scene.renderer.press(.escape)
        await scene.renderer.type("f")
        let shown = await scene.renderer.text
        let prompt = await scene.renderer.line(size.height - 1)
        await scene.renderer.type("d")
        await scene.renderer.shutdown()
        #expect(shown.contains("[a]   [e1] textbox \"Email\""))
        #expect(shown.contains("[g]   [e5] link \"Forgot password?\""))
        #expect(shown.contains("[d]   [e3] checkbox"))
        #expect(prompt.hasPrefix("follow hint ▸  (5 matching · esc cancel)"))
        #expect(scene.recorder.intents == [.click(ref: 3)])
        #expect(scene.store.state.prompt == .idle && scene.store.state.hints.isEmpty)
        #expect(scene.store.state.focusedRowID == "@e3")
    }

    @Test func moreThanNineElementsTakeTwoLetters() {
        let buttons = (1...12).map { SnapshotNode(role: "button", name: "B\($0)", ref: .element($0)) }
        var state = TUIFixtures.state(.humanControl)
        state.cancelPrompt()
        state.apply(snapshot: Snapshot(tab: "t1", url: "", title: "", generation: 9, nodes: buttons))
        #expect(state.handle(Self.key(.character("f"))) == .handled())
        #expect(state.hints.map(\.code).prefix(2) == ["aa", "as"] && state.hints.count == 12)
        #expect(state.handle(Self.key(.character("s"))) == .handled())
        #expect(state.hints.map(\.code) == ["sa", "ss", "sd"] && state.promptText == "s")
        #expect(state.handle(Self.key(.character("d"))) == .handled([.click(ref: 12)]))
        #expect(state.prompt == .idle)
        _ = state.handle(Self.key(.character("f")))
        _ = state.handle(Self.key(.character("z")))
        #expect(state.status == "no hint \"z\"" && state.prompt == .idle)
        _ = state.handle(Self.key(.character("f")))
        _ = state.handle(Self.key(.escape))
        #expect(state.prompt == .idle && state.hints.isEmpty)
        var empty = TUIFixtures.state(.idle)
        #expect(empty.handle(Self.key(.character("f"))) == .handled())
        #expect(empty.status == "no interactive elements on this page" && empty.prompt == .idle)
    }
}
