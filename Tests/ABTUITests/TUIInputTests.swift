import ABCore
import ABProtocol
import ABTUI
import TerminalUI
import Testing

/// Keys, the command line and the requests they become, as pure state changes.
@Suite struct TUIInputTests {
    static func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> TerminalUI.KeyPress {
        TerminalUI.KeyPress(key: key, modifiers: modifiers)
    }

    // MARK: - Keys

    @Test func keysOfTheSceneMapToIntents() {
        var state = TUIFixtures.state(.humanControl)
        state.cancelPrompt()
        #expect(state.handle(Self.key(.character("h"))) == .handled([.handback]))
        #expect(state.handle(Self.key(.character("["))) == .handled([.back]))
        #expect(state.handle(Self.key(.character("]"))) == .handled([.forward]))
        #expect(state.handle(Self.key(.character("R"), .shift)) == .handled([.reload]))
        #expect(state.handle(Self.key(.character("2"))) == .handled([.switchTab(TUIFixtures.tab(2))]))
        #expect(state.handle(Self.key(.character("7"))) == .handled())
        #expect(state.status == "no tab t7")
        #expect(state.handle(Self.key(.character("q"))) == .handled([.quit]))
        #expect(state.handle(Self.key(.character("p"))) == .handled([.setMode(.pixel)]))
        #expect(state.mode == .pixel)
        #expect(state.handle(Self.key(.character("z"))) == .ignored)
        #expect(state.handle(Self.key(.character("q"), .control)) == .ignored)
        #expect(state.handle(Self.key(.tab)) == .ignored)
        #expect(state.handle(Self.key(.escape)) == .handled())
        #expect(state.status.isEmpty)
    }

    @Test func intentsThatChangeThePageNeedTheLease() {
        var state = TUIFixtures.state(.populated)
        let guarded: [BrowserTUIIntent] = [
            .handback, .click(ref: 1), .fill(ref: 1, text: Redacted("a")), .type(ref: 1, text: Redacted("a")),
            .press(key: "Enter", ref: nil), .back, .forward, .reload, .switchTab(.first),
            .pointerClick(x: 1, y: 1), .pointerScroll(x: 1, y: 1, deltaY: 1), .pointerDown(x: 1, y: 1),
            .pointerDragMove(x: 1, y: 1), .pointerUp(x: 1, y: 1)
        ]
        for intent in guarded {
            state.status = ""
            #expect(intent.needsLease)
            #expect(state.admit(intent).isEmpty)
            #expect(state.status == BrowserTUIState.takeoverHint)
        }
        for intent in [BrowserTUIIntent.refresh, .takeover, .setMode(.pixel), .pixelViewport(cols: 1, rows: 1), .quit] {
            #expect(!intent.needsLease)
            #expect(state.admit(intent) == [intent])
        }
        if let url = try? PageURL(parsing: "https://example.com/") {
            #expect(state.admit(.navigate(url)).isEmpty)
        }
    }

    @Test func activationDependsOnTheRowAndTheLease() {
        var state = TUIFixtures.state(.populated)
        #expect(state.activateFocusedRow().isEmpty)
        #expect(state.status == "move to an element with ↑ and ↓ first")
        state.focusedRowID = "@e4"
        #expect(state.activateFocusedRow().isEmpty)
        #expect(state.status == BrowserTUIState.takeoverHint)
        TUIFixtures.takeControl(of: &state)
        #expect(state.activateFocusedRow() == [.click(ref: 4)])
        #expect(state.activate(rowID: "@e2").isEmpty)
        let password = TUIEditor(ref: 2, label: "textbox \"Password\"", kind: .fill, isSecure: true, role: "textbox")
        #expect(state.prompt == .editor(password))
        state.cancelPrompt()
        #expect(state.activate(rowID: "heading|Sign in#0").isEmpty)
        #expect(state.focusedRowID == "@e2")
        var empty = TUIFixtures.state(.idle)
        #expect(empty.activateFocusedRow().isEmpty)
        #expect(empty.status == "nothing to act on yet")
    }

    /// A key that arrives before the field has the keyboard still belongs to the open prompt. Without
    /// this, the `q` of a password typed fast would quit and its `p` would switch the mode.
    @Test func keysOfAnOpenPromptNeverRunAsCommands() {
        var state = TUIFixtures.state(.humanControl)
        for character in "quit p:h" {
            let key: KeyEquivalent = character == " " ? .space : .character(character)
            #expect(state.handle(Self.key(key)) == .handled())
        }
        #expect(state.handle(Self.key(.character("X"), .shift)) == .handled())
        #expect(state.handle(Self.key(.delete)) == .handled())
        #expect(state.handle(Self.key(.downArrow)) == .handled())
        #expect(state.handle(Self.key(.character("c"), .option)) == .handled())
        #expect(state.promptText == "quit p:h")
        #expect(state.mode == .semantic)
        #expect(state.focusedRowID == "@e2")
        #expect(state.handle(Self.key(.return)) == .handled([.fill(ref: 2, text: Redacted("quit p:h"))]))
        #expect(state.promptText.isEmpty)
        #expect(state.prompt == .idle)
    }

    @Test func submittingAnInputWithoutTheLeaseSendsNothing() {
        var state = TUIFixtures.state(.humanControl)
        state.promptText = TUIFixtures.secret
        state.lease.isHeldHere = false
        #expect(state.submitPrompt().isEmpty)
        #expect(state.promptText.isEmpty)
        #expect(state.status == BrowserTUIState.takeoverHint)
        #expect(state.submitPrompt().isEmpty)
    }

    // MARK: - Command line

    @Test func theCommandLineParsesEveryCommand() throws {
        let rows = SemanticTree.rows(of: TUIFixtures.loginSnapshot())
        func parse(_ line: String) -> TUICommandOutcome { TUICommandLine.parse(line, rows: rows) }
        #expect(parse("q") == .intent(.quit))
        #expect(parse("  Takeover ") == .intent(.takeover))
        #expect(parse("handback") == .intent(.handback))
        #expect(parse("snapshot") == .intent(.refresh))
        #expect(parse("pixel") == .intent(.setMode(.pixel)))
        #expect(parse("semantic") == .intent(.setMode(.semantic)))
        #expect(parse("back") == .intent(.back))
        #expect(parse("open https://example.com/a?b=1") == .intent(.navigate(try PageURL(parsing: "https://example.com/a?b=1"))))
        #expect(parse("goto example.com") == .intent(.navigate(try PageURL(parsing: "https://example.com"))))
        #expect(parse("click @e4") == .intent(.click(ref: 4)))
        #expect(parse("fill @e1 ada lovelace") == .intent(.fill(ref: 1, text: Redacted("ada lovelace"))))
        #expect(parse("type @e1 x") == .intent(.type(ref: 1, text: Redacted("x"))))
        // The command line names the role of the element, as Return on its row does.
        let email = TUIEditor(ref: 1, label: "textbox \"Email\"", kind: .fill, isSecure: false, role: "textbox")
        #expect(parse("fill @e1") == .edit(email))
        let masked = TUIEditor(ref: 2, label: "textbox \"Password\"", kind: .type, isSecure: true, role: "textbox")
        #expect(parse("type @e2") == .edit(masked))
        #expect(parse("fill @e9") == .edit(TUIEditor(ref: 9, label: "element", kind: .fill, isSecure: false)))
        #expect(parse("press Enter") == .intent(.press(key: "Enter", ref: nil)))
        #expect(parse("press Control+a @e1") == .intent(.press(key: "Control+a", ref: 1)))
        #expect(parse("tab t2") == .intent(.switchTab(TUIFixtures.tab(2))))
    }

    @Test func theCommandLineRefusesWhatItCannotRun() {
        let rows = SemanticTree.rows(of: TUIFixtures.loginSnapshot())
        let refused = [
            "", "   ", "q now", "open", "open javascript:alert(1)", "open file:///etc/passwd", "click", "click e4",
            "click @f1", "click @e1 @e2", "fill", "fill nothing", "press", "press NoSuchKey", "press Enter @e1 x",
            "press Enter nope", "tab", "tab 2", "tab t0", "frobnicate"
        ]
        for line in refused {
            guard case .failure(let message) = TUICommandLine.parse(line, rows: rows) else {
                Issue.record("\(line) was not refused")
                continue
            }
            #expect(!message.isEmpty)
        }
        // The text of a protected field must go through the masked input, and the refusal does not
        // repeat it.
        guard case .failure(let message) = TUICommandLine.parse("fill @e2 \(TUIFixtures.secret)", rows: rows) else {
            Issue.record("a secret on the command line was accepted")
            return
        }
        #expect(message == "@e2 is protected: run `fill @e2` and use the masked input")
    }

    // MARK: - Requests

    @Test func everyPageIntentBecomesAValidHumanInput() throws {
        let url = try PageURL(parsing: "https://example.com/")
        let secret = Redacted(TUIFixtures.secret)
        let cases: [(BrowserTUIIntent, HumanAction)] = [
            (.click(ref: 3), .click), (.fill(ref: 2, text: secret), .fill), (.type(ref: 2, text: secret), .type),
            (.press(key: "Enter", ref: nil), .press), (.press(key: "Tab", ref: 4), .press),
            (.navigate(url), .navigate), (.back, .back), (.forward, .forward), (.reload, .reload),
            (.switchTab(TUIFixtures.tab(2)), .tabSwitch), (.pointerClick(x: 10, y: 20), .mouseClick),
            (.pointerScroll(x: 10, y: 20, deltaY: -100), .mouseScroll), (.pointerDown(x: 10, y: 20), .mouseDown),
            (.pointerDragMove(x: 10, y: 20), .mouseDragMove), (.pointerUp(x: 10, y: 20), .mouseUp)
        ]
        for (intent, action) in cases {
            let params = try #require(intent.humanInput(session: .default, owner: TUIFixtures.owner))
            #expect(params.action == action)
            #expect(params.owner == TUIFixtures.owner)
            #expect(throws: Never.self) { try params.validated() }
            #expect(!"\(params)".contains(TUIFixtures.secret))
        }
        let fill = try #require(BrowserTUIIntent.fill(ref: 2, text: secret).humanInput(session: .default, owner: .cli))
        #expect(fill.target == .elementRef(2))
        #expect(fill.text?.expose() == TUIFixtures.secret)
        let scroll = BrowserTUIIntent.pointerScroll(x: 10, y: 20, deltaY: -100)
        let wheel = scroll.humanInput(session: .default, owner: .cli)
        #expect(wheel?.x == 10 && wheel?.y == 20 && wheel?.deltaY == -100)
        for intent in [BrowserTUIIntent.refresh, .takeover, .handback, .setMode(.pixel), .quit] {
            #expect(intent.humanInput(session: .default, owner: .cli) == nil)
        }
    }

    @Test func theSnapshotRequestNeverReplacesADiffBaseline() {
        let params = TUIRequests.snapshot(session: .default)
        #expect(params.mode == .interactive)
        // Only a snapshot without limits becomes the baseline of `snapshot --diff`.
        #expect(params.maxTokens == TUIRequests.snapshotTokenBudget)
        #expect(params.diff == nil)
    }
}
