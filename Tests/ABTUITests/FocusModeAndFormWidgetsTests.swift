import ABCore
import ABProtocol
@testable import ABTUI
import TerminalUI
import Testing

/// Pages and states for the locked theme, focus mode and the inline form widgets.
enum FocusFormFixtures {
    static func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> TerminalUI.KeyPress {
        TerminalUI.KeyPress(key: key, modifiers: modifiers)
    }

    static func text(_ name: String) -> SnapshotNode {
        SnapshotNode(role: "text", name: name)
    }

    static func link(_ name: String, _ number: Int) -> SnapshotNode {
        SnapshotNode(role: "link", name: name, ref: .element(number))
    }

    /// A banner link and `navLinks` navigation links before a main text of three sections, the first of
    /// which has a link of its own (`@e90`). With `hasMain` false the sections sit outside any landmark.
    static func article(navLinks: Int = 8, hasMain: Bool = true, url: String = "https://wiki.example/browser")
        -> Snapshot {
        let banner = SnapshotNode(role: "banner", children: [link("Wiki home", 1)])
        let items = (0..<navLinks).map { SnapshotNode(role: "listitem", children: [link("Topic \($0)", 10 + $0)]) }
        let navigation = SnapshotNode(role: "navigation", children: [SnapshotNode(role: "list", children: items)])
        var sections: [SnapshotNode] = []
        for (index, title) in ["Overview", "Features", "Security"].enumerated() {
            sections.append(SnapshotNode(role: "heading", name: title, level: 2))
            for line in 0..<6 {
                var children = [text("\(title) paragraph \(line) explains the browser.")]
                if index == 0, line == 0 { children.append(link("spec", 90)) }
                sections.append(SnapshotNode(role: "paragraph", children: children))
            }
        }
        let body = hasMain ? [SnapshotNode(role: "main", children: sections)] : sections
        return Snapshot(tab: "t1", url: url, title: "Browser", generation: 4, nodes: [banner, navigation] + body)
    }

    static func options(_ count: Int, selected: Int = 0) -> [SnapshotNode] {
        (0..<count).map { index in
            SnapshotNode(role: "option", name: "Opt \(index)", states: index == selected ? ["selected"] : [])
        }
    }

    /// A select of ten options, two radios, two checkboxes and a textarea.
    static func form() -> Snapshot {
        let controls = [
            SnapshotNode(
                role: "combobox", name: "Sort", value: "Opt 0", ref: .element(1),
                children: [SnapshotNode(role: "group", children: options(10))]),
            SnapshotNode(role: "radio", name: "Fast", states: ["checked"], ref: .element(2)),
            SnapshotNode(role: "radio", name: "Slow", ref: .element(3)),
            SnapshotNode(role: "checkbox", name: "Korean", states: ["checked"], ref: .element(4)),
            SnapshotNode(role: "checkbox", name: "Bold", ref: .element(5)),
            SnapshotNode(
                role: "textbox", name: "Reply", value: "Hello", states: [TreeRow.multilineState], ref: .element(6))
        ]
        let nodes = [SnapshotNode(role: "main", children: [SnapshotNode(role: "heading", name: "Reply", level: 1)]
            + controls)]
        return Snapshot(tab: "t1", url: "https://news.example/item", title: "Thread", generation: 5, nodes: nodes)
    }

    /// The person at the TUI holds the lease and reads `snapshot` in `mode`, the logs hidden.
    static func state(_ snapshot: Snapshot, mode: BrowserTUIMode = .reader) -> BrowserTUIState {
        var state = TUIFixtures.state(.populated)
        TUIFixtures.takeControl(of: &state)
        state.showsLogs = false
        if mode != .semantic { _ = state.admit(.setMode(mode)) }
        state.apply(snapshot: snapshot)
        state.status = ""
        return state
    }

    static func lines(of renderer: TestRenderer) async -> [String] {
        await renderer.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}

/// The `editorial-amber` tokens and the 72-column reading measure.
@Suite struct TUIThemeTests {
    @Test func theLockedWarmGraphiteAmberTokens() {
        #expect(TUITheme.accent == .rgb(red: 0xE5, green: 0xA0, blue: 0x24))
        #expect(TUITheme.textSecondary == .rgb(red: 0x9A, green: 0x91, blue: 0x84))
        #expect(TUITheme.success == .rgb(red: 0x52, green: 0xC9, blue: 0x7D))
        #expect(TUITheme.danger == .rgb(red: 0xF8, green: 0x71, blue: 0x71))
        #expect(TUITheme.warning == TUITheme.accent)
        #expect(TUITheme.gutter == "▌ ")
        #expect(ReaderDocument.maximumMeasure == 72)
        #expect(ReaderDocument.measure(for: 200) == 72)
    }

    @Test func inactiveRefsAreMutedAndTheHumanLeaseIsAmber() async {
        var state = FocusFormFixtures.state(FocusFormFixtures.article())
        state.focusedRowID = nil
        let scene = await TUIScene.start(state, size: TerminalSize(width: 120, height: 40))
        let buffer = await scene.renderer.buffer
        let lines = await FocusFormFixtures.lines(of: scene.renderer)
        await scene.renderer.shutdown()
        guard let row = lines.firstIndex(where: { $0.contains("spec [e90]") }),
              let range = lines[row].firstRange(of: "[e90]") else {
            Issue.record("the paragraph with a link is not drawn")
            return
        }
        let start = lines[row].distance(from: lines[row].startIndex, to: range.lowerBound)
        #expect((start..<(start + 5)).allSatisfy { buffer[$0, row].foreground == TUITheme.textSecondary })
        #expect(HeaderBar.leaseColor(TUILease(state: .humanControl, isHeldHere: true)) == TUITheme.accent)
        #expect(TUITone.human.color == TUITheme.accent)
    }
}

/// Focus mode: the chrome before `main` folds into one line, `m` and `:focus`, and `{` / `}`.
@Suite struct FocusModeTests {
    typealias Fixture = FocusFormFixtures

    @Test func sixOrMoreLinesOfChromeBeforeMainFoldIntoOneLine() {
        let document = ReaderDocument(snapshot: Fixture.article())
        let folded = document.rows(width: 120, focusMode: true, chromeExpanded: false)
        #expect(folded.first?.text == "▸ navigation & toc (9 lines folded) · m toggle")
        #expect(folded.first?.blockID == ReaderDocument.foldID)
        #expect(folded.first?.style == .fold)
        #expect(!folded.contains { $0.text.contains("Topic 3") || $0.text.contains("Wiki home") })
        #expect(folded.contains { $0.text == "## Overview" })
        let expanded = document.rows(width: 120, focusMode: true, chromeExpanded: true)
        #expect(expanded.first?.text == "▾ navigation & toc (9 lines shown) · m fold")
        #expect(expanded.contains { $0.text.contains("Topic 3 [e13]") })
        #expect(document.rows(width: 120) == document.rows(width: 120, focusMode: false, chromeExpanded: false))
        // The fold line and the blank line after it come on top of the unfolded lines.
        #expect(document.rows(width: 120).count == expanded.count - 2)
    }

    @Test func shortChromeOrAPageWithoutMainNeverFolds() {
        for snapshot in [Fixture.article(navLinks: 4), Fixture.article(hasMain: false)] {
            let document = ReaderDocument(snapshot: snapshot)
            let rows = document.rows(width: 120, focusMode: true, chromeExpanded: false)
            #expect(rows == document.rows(width: 120))
            #expect(!rows.contains { $0.style == .fold })
        }
        #expect(ReaderDocument(snapshot: Fixture.article(navLinks: 4)).blocks.first?.landmark == .chrome)
        #expect(ReaderDocument(snapshot: Fixture.article(hasMain: false)).blocks.last?.landmark == .other)
    }

    @Test func mTogglesFocusModeAndFoldsTheNavigationBack() {
        var state = Fixture.state(Fixture.article())
        #expect(state.focusMode && !state.chromeExpanded)
        let folded = state.readerLineCount
        #expect(state.handle(Fixture.key(.character("m"))) == .handled())
        #expect(!state.focusMode && state.status == "focus mode off")
        #expect(state.readerLineCount == folded + 8)
        _ = state.handle(Fixture.key(.character("m")))
        #expect(state.focusMode && state.status == "focus mode on")
        state.toggleChrome()
        #expect(state.chromeExpanded && state.readerLineCount == folded + 10)
        _ = state.handle(Fixture.key(.character("m")))
        #expect(state.focusMode && !state.chromeExpanded && state.readerLineCount == folded)
    }

    @Test func theFocusCommandSetsOrTogglesFocusMode() {
        var state = Fixture.state(Fixture.article())
        for (line, expected) in [("focus off", false), ("focus on", true), ("focus toggle", false), ("focus", true)] {
            state.prompt = .command
            state.promptText = line
            #expect(state.submitPrompt().isEmpty)
            #expect(state.focusMode == expected, "\(line)")
        }
        #expect(TUICommandLine.parse("focus ON", rows: []) == .focus(true))
        #expect(TUICommandLine.parse("focus maybe", rows: []) == .failure(TUICommandLine.focusUsage))
        #expect(TUICommandLine.parse("focus on off", rows: []) == .failure(TUICommandLine.focusUsage))
    }

    @Test func bracesJumpBetweenHeadingsAndBracketsStayBackAndForward() {
        var state = Fixture.state(Fixture.article())
        state.setReaderViewport(width: 120, height: 6)
        let rows = state.readerRows(width: 120)
        let headings = rows.indices.filter { rows[$0].style == .heading }
        #expect(headings.count == 3)
        _ = state.handle(Fixture.key(.character("}")))
        #expect(state.readerScrollTop == headings[0] && state.status == "section 1/3 · Overview")
        _ = state.handle(Fixture.key(.character("}"), .shift))
        #expect(state.readerScrollTop == headings[1] && state.status == "section 2/3 · Features")
        _ = state.handle(Fixture.key(.character("}")))
        _ = state.handle(Fixture.key(.character("{")))
        #expect(state.readerScrollTop == headings[1] && state.status == "section 2/3 · Features")
        #expect(state.handle(Fixture.key(.character("["))).intents == [.back])
        #expect(state.handle(Fixture.key(.character("]"))).intents == [.forward])

        var bare = Fixture.state(
            Snapshot(tab: "t1", url: "https://plain.example/", title: "", generation: 1, nodes: [Fixture.text("x")]))
        _ = bare.handle(Fixture.key(.character("}")))
        #expect(bare.status == "no sections")
    }

    @Test func navigationFoldsTheNavigationAgain() {
        var state = Fixture.state(Fixture.article())
        state.toggleChrome()
        #expect(state.chromeExpanded)
        state.apply(snapshot: Fixture.article(url: "https://wiki.example/browser#Security"))
        #expect(state.chromeExpanded)
        state.apply(snapshot: Fixture.article(url: "https://wiki.example/other"))
        #expect(!state.chromeExpanded && state.focusMode)
        #expect(state.readerLineCount == state.readerRows(width: state.readerViewportWidth).count)
    }

    @Test func tabFocusOnAFoldedLinkUnfoldsTheNavigation() {
        var state = Fixture.state(Fixture.article())
        _ = state.handle(Fixture.key(.tab))
        #expect(state.focusedRowID == "@e1")
        #expect(state.chromeExpanded)
    }

    @Test func theFoldLineIsDrawnAndAClickOnItUnfolds() async {
        let scene = await TUIScene.start(Fixture.state(Fixture.article()), size: TerminalSize(width: 120, height: 40))
        let lines = await FocusFormFixtures.lines(of: scene.renderer)
        guard let row = lines.firstIndex(where: { $0.contains("▸ navigation & toc (9 lines folded)") }),
              let range = lines[row].firstRange(of: "▸ navigation") else {
            Issue.record("the fold line is not drawn")
            await scene.renderer.shutdown()
            return
        }
        let column = lines[row].distance(from: lines[row].startIndex, to: range.lowerBound)
        #expect(lines[row].contains("▌ ▸ navigation"))
        #expect(!lines.contains { $0.contains("Topic 3") })
        await scene.renderer.click(x: column, y: row)
        let unfolded = await scene.renderer.contains("Topic 3 [e13]")
        await scene.renderer.shutdown()
        #expect(scene.store.state.chromeExpanded)
        #expect(unfolded)
    }
}
