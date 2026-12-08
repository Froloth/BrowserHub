import ABCore
import ABProtocol
@testable import ABTUI
import TerminalUI
import Testing

/// Non-modal inline forms: the anchored select popover, radio and checkbox marks, and the textarea drawer.
@Suite struct InlineFormWidgetTests {
    typealias Fixture = FocusFormFixtures

    static func opened(_ mode: BrowserTUIMode = .reader) -> BrowserTUIState {
        var state = Fixture.state(Fixture.form(), mode: mode)
        state.focusedRowID = "@e1"
        _ = state.activateFocusedRow()
        return state
    }

    // MARK: - Select

    @Test func aSelectCarriesItsOptionsAndOpensThePopover() {
        let rows = SemanticTree.rows(of: Fixture.form())
        guard let select = rows.first(where: { $0.elementNumber == 1 }) else {
            Issue.record("the select row is missing")
            return
        }
        #expect(select.options.map(\.label) == (0..<10).map { "Opt \($0)" })
        #expect(select.options.map(\.isSelected) == [true] + Array(repeating: false, count: 9))
        #expect(select.activation == .select(options: select.options))
        let state = Self.opened()
        #expect(state.prompt == .select(TUISelectPrompt(ref: 1, label: "Sort", options: select.options, cursor: 0)))
        #expect(PromptBar.field(of: state.prompt) == nil)
    }

    @Test func thePopoverShowsAtMostFiveOptionsAroundTheCursor() {
        let options = (0..<10).map { TUISelectOption(label: "Opt \($0)", isSelected: $0 == 3) }
        let top = BrowserTUIState.popoverLines(for: TUISelectPrompt(ref: 1, label: "Sort", options: options))
        #expect(top.map(\.text) == ["▌ ○ Opt 0", "▌ ○ Opt 1", "▌ ○ Opt 2", "▌ ● Opt 3", "▌ ○ Opt 4"])
        #expect(top.map(\.isCursor) == [true, false, false, false, false])
        let end = BrowserTUIState.popoverLines(
            for: TUISelectPrompt(ref: 1, label: "Sort", options: options, cursor: 9))
        #expect(end.count == 5 && end.last?.text == "▌ ○ Opt 9" && end.last?.isCursor == true)
    }

    @Test func thePopoverIsDrawnInlineBeneathItsElementInBothPanes() async {
        for mode in [BrowserTUIMode.reader, .semantic] {
            let scene = await TUIScene.start(Self.opened(mode), size: TerminalSize(width: 120, height: 40))
            let lines = await Fixture.lines(of: scene.renderer)
            await scene.renderer.shutdown()
            let anchor = mode == .reader ? "[e1] Sort [ Opt 0 ▾ ]" : "[e1] combobox \"Sort\""
            guard let row = lines.firstIndex(where: { $0.contains(anchor) }) else {
                Issue.record("the select is not drawn in \(mode)")
                continue
            }
            let options = lines.filter { $0.contains("▌ ○ Opt") || $0.contains("▌ ● Opt") }
            #expect(options.count == 5, "\(mode)")
            #expect(lines[row + 1].contains("▌ ● Opt 0"), "\(mode)")
            #expect(lines.contains { $0.contains("Page (\(mode.rawValue))") })
            #expect(lines.contains { $0.contains("select @e1 Sort ▸ 1/10") })
        }
    }

    @Test func jkAndReturnChooseAnOptionAsHumanSelect() throws {
        var state = Self.opened()
        _ = state.handle(Fixture.key(.character("j")))
        _ = state.handle(Fixture.key(.downArrow))
        _ = state.handle(Fixture.key(.character("k")))
        let outcome = state.handle(Fixture.key(.return))
        #expect(outcome.intents == [.select(ref: 1, values: ["Opt 1"])])
        #expect(state.prompt == .idle)
        #expect(BrowserTUIIntent.select(ref: 1, values: ["Opt 1"]).needsLease)
        let params = try #require(
            BrowserTUIIntent.select(ref: 1, values: ["Opt 1"]).humanInput(session: .default, owner: .cli))
        #expect(params.action == .select)
        #expect(params.target == .elementRef(1))
        #expect(params.values == ["Opt 1"])
        var spaced = Self.opened()
        #expect(spaced.handle(Fixture.key(.space)).intents == [.select(ref: 1, values: ["Opt 0"])])
    }

    @Test func escapeClosesThePopoverWithFocusAndScrollKept() {
        var state = Self.opened()
        let top = state.readerScrollTop
        _ = state.handle(Fixture.key(.character("j")))
        let outcome = state.handle(Fixture.key(.escape))
        #expect(outcome == .handled())
        #expect(state.prompt == .idle)
        #expect(state.focusedRowID == "@e1" && state.readerScrollTop == top)
        _ = state.handle(Fixture.key(.character("q")))
        #expect(state.prompt == .idle)
    }

    // MARK: - Radio and checkbox

    @Test func radiosAndCheckboxesShowTheirMarks() {
        let texts = ReaderDocument(snapshot: Fixture.form()).blocks.map(\.text)
        #expect(texts.contains("(●) [e2] Fast"))
        #expect(texts.contains("( ) [e3] Slow"))
        #expect(texts.contains("[x] [e4] Korean"))
        #expect(texts.contains("[ ] [e5] Bold"))
        #expect(texts.contains("[e1] Sort [ Opt 0 ▾ ]"))
        #expect(texts.contains("[e6] Reply (textarea): Hello"))
    }

    @Test func returnTogglesInTheReaderWhereSpaceStillPages() {
        var reader = Fixture.state(Fixture.form())
        reader.focusedRowID = "@e4"
        #expect(reader.handle(Fixture.key(.space)).intents.isEmpty)
        #expect(reader.handle(Fixture.key(.return)).intents == [.click(ref: 4)])
        var semantic = Fixture.state(Fixture.form(), mode: .semantic)
        semantic.focusedRowID = "@e2"
        #expect(semantic.handle(Fixture.key(.space)).intents == [.click(ref: 2)])
        #expect(semantic.handle(Fixture.key(.return)).intents == [.click(ref: 2)])
    }

    // MARK: - Textarea

    @Test func returnAddsALineAndControlReturnFillsTheTextarea() {
        var state = Fixture.state(Fixture.form())
        state.focusedRowID = "@e6"
        _ = state.activateFocusedRow()
        guard case .editor(let editor) = state.prompt else {
            Issue.record("the textarea did not open")
            return
        }
        #expect(editor.isMultiline && !editor.isSecure)
        #expect(state.promptText == "Hello")
        #expect(PromptBar.field(of: state.prompt) == nil)
        #expect(state.handle(Fixture.key(.return)).intents.isEmpty)
        _ = state.handle(Fixture.key(.character("W")))
        #expect(state.promptText == "Hello\nW")
        #expect(state.prompt == .editor(editor))
        let sent = state.handle(Fixture.key(.return, .control)).intents
        #expect(sent == [.fill(ref: 6, text: Redacted("Hello\nW"))])
        #expect(state.prompt == .idle && state.promptText.isEmpty)
    }

    @Test func escapeClosesTheTextareaWithoutSending() {
        var state = Fixture.state(Fixture.form())
        state.focusedRowID = "@e6"
        _ = state.activateFocusedRow()
        #expect(state.handle(Fixture.key(.escape)).intents.isEmpty)
        #expect(state.prompt == .idle && state.promptText.isEmpty)
    }

    @Test func theDrawerTakesFourLinesAndLeavesThePaneInView() async {
        var state = Fixture.state(Fixture.form())
        state.focusedRowID = "@e6"
        _ = state.activateFocusedRow()
        state.promptText = "one\ntwo\nthree\nfour"
        guard case .editor(let editor) = state.prompt else {
            Issue.record("the textarea did not open")
            return
        }
        let drawn = BrowserTUIState.drawerLines(for: editor, text: state.promptText)
        #expect(drawn.count == 4 && PromptBar.height(of: state.prompt) == 4)
        #expect(drawn[0].hasPrefix("▌ [e6] textbox \"Reply\" (textarea · 4 lines)"))
        #expect(drawn[0].hasSuffix("⏎ newline · Ctrl+⏎ / ^D submit · Esc cancel"))
        #expect(Array(drawn.dropFirst()) == ["▌ two", "▌ three", "▌ four▏"])
        let scene = await TUIScene.start(state, size: TerminalSize(width: 120, height: 40))
        let lines = await Fixture.lines(of: scene.renderer)
        await scene.renderer.shutdown()
        let bottom = Array(lines.suffix(5).filter { !$0.isEmpty }.suffix(4))
        #expect(bottom.first?.contains("(textarea · 4 lines)") == true, "\(bottom)")
        #expect(bottom.last?.contains("▌ four▏") == true, "\(bottom)")
        #expect(lines.contains { $0.contains("Page (reader)") })
        #expect(lines.contains { $0.contains("(●) [e2] Fast") })
    }
}
