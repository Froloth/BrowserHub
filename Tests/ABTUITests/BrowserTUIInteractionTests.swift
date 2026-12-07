import ABCore
import ABProtocol
import ABTUI
import Synchronization
import TerminalUI
import Testing

/// Keys and the mouse, driven through the real view tree.
@Suite struct BrowserTUIInteractionTests {
    static let wide = TerminalSize(width: 120, height: 40)

    @Test func arrowKeysMoveFocusBetweenElements() async {
        let scene = await TUIScene.start(.populated, size: Self.wide)
        await scene.renderer.press(.downArrow)
        #expect(await scene.renderer.contains("▸   [e1] textbox \"Email\""))
        await scene.renderer.press(.downArrow)
        await scene.renderer.type("j")
        #expect(await scene.renderer.contains("▸   [e3] checkbox"))
        await scene.renderer.press(.upArrow)
        #expect(await scene.renderer.contains("▸   [e2] textbox \"Password\""))
        await scene.renderer.type("G")
        #expect(scene.store.state.focusedRowID == "@e5")
        await scene.renderer.type("g")
        #expect(scene.store.state.focusedRowID == "@e1")
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents.isEmpty)
    }

    @Test func actingWithoutTheLeaseOnlyShowsAHint() async {
        let scene = await TUIScene.start(.populated, size: Self.wide)
        await scene.renderer.press(.downArrow)
        await scene.renderer.press(.return)
        #expect(await scene.renderer.line(39) == BrowserTUIState.takeoverHint)
        await scene.renderer.type("]")
        await scene.renderer.type("R")
        #expect(scene.recorder.intents.isEmpty)
        await scene.renderer.type("t")
        await scene.renderer.type("r")
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.takeover, .refresh])
    }

    @Test func returnClicksAButtonAndOpensTheInputOfAField() async {
        let scene = await TUIScene.start(.humanControl, size: Self.wide)
        await scene.renderer.press(.escape)
        #expect(scene.store.state.prompt == .idle)
        await scene.renderer.type("jj")
        await scene.renderer.press(.return)
        #expect(scene.recorder.intents == [.click(ref: 4)])
        await scene.renderer.type("g")
        await scene.renderer.press(.return)
        #expect(await scene.renderer.line(39).hasPrefix("fill @e1 textbox \"Email\" ▸"))
        await scene.renderer.type("ada")
        #expect(await scene.renderer.line(39).contains("▸ ada"))
        await scene.renderer.press(.return)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.click(ref: 4), .fill(ref: 1, text: Redacted("ada"))])
    }

    @Test func aSecretIsSentRedactedAndNeverDrawn() async {
        let scene = await TUIScene.start(.humanControl, size: Self.wide)
        await scene.renderer.type(TUIFixtures.secret)
        await scene.renderer.press(.return)
        let text = await scene.renderer.text
        let written = await scene.renderer.writtenText
        let state = scene.store.state
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.fill(ref: 2, text: Redacted(TUIFixtures.secret))])
        #expect("\(scene.recorder.intents)".contains(TUIFixtures.secret) == false)
        #expect(state.prompt == .idle)
        #expect(state.promptText.isEmpty)
        #expect(state.status == "sending input to @e2 [redacted]")
        #expect(!text.contains(TUIFixtures.secret))
        #expect(!written.contains(TUIFixtures.secret))
        #expect(!"\(state)".contains(TUIFixtures.secret))
    }

    @Test func escapeDropsWhatWasTypedIntoTheMaskedInput() async {
        let scene = await TUIScene.start(.humanControl, size: Self.wide)
        await scene.renderer.type(TUIFixtures.secret)
        await scene.renderer.press(.escape)
        let state = scene.store.state
        let written = await scene.renderer.writtenText
        await scene.renderer.shutdown()
        #expect(state.prompt == .idle)
        #expect(state.promptText.isEmpty)
        #expect(scene.recorder.intents.isEmpty)
        #expect(!written.contains(TUIFixtures.secret))
    }

    @Test func theCommandLineRunsCommands() async {
        let scene = await TUIScene.start(.humanControl, size: Self.wide)
        await scene.renderer.press(.escape)
        await scene.renderer.type(":")
        #expect(await scene.renderer.line(39).hasPrefix(":"))
        await scene.renderer.type("open example.com/a")
        #expect(await scene.renderer.line(39) == ":open example.com/a")
        await scene.renderer.press(.return)
        await scene.renderer.type(":press Enter @e4")
        await scene.renderer.press(.return)
        await scene.renderer.type(":fill @e2 " + "typed-in-the-open")
        await scene.renderer.press(.return)
        let refusal = await scene.renderer.line(39)
        await scene.renderer.type(":nonsense")
        await scene.renderer.press(.return)
        let unknown = await scene.renderer.line(39)
        await scene.renderer.shutdown()
        let url = try? PageURL(parsing: "https://example.com/a")
        #expect(scene.recorder.intents == [url.map { .navigate($0) }, .press(key: "Enter", ref: 4)])
        #expect(refusal.hasPrefix("@e2 is protected"))
        #expect(unknown.hasPrefix("unknown command nonsense"))
    }

    @Test func quitCommandsCallExitTerminal() async {
        let exits = Mutex(0)
        let store = ObservableStore(TUIFixtures.state(.populated))
        let view = BrowserTUIView(store: store)
            .environment(\.exitTerminal, ExitTerminalAction { exits.withLock { $0 += 1 } })
        let renderer = await TestRenderer.start(view, size: Self.wide)
        await renderer.type(":q")
        #expect(exits.withLock { $0 } == 0)
        await renderer.press(.return)
        #expect(exits.withLock { $0 } == 1)
        await renderer.type("q")
        await renderer.shutdown()
        #expect(exits.withLock { $0 } == 2)
    }

    @Test func aClickFocusesARowAndASecondClickActivatesIt() async {
        let scene = await TUIScene.start(.humanControl, size: Self.wide)
        await scene.renderer.press(.escape)
        // Row 4 is the first row of the tree; the button is the sixth line of it.
        await scene.renderer.click(x: 12, y: 9)
        #expect(scene.store.state.focusedRowID == "@e4")
        #expect(scene.recorder.intents.isEmpty)
        await scene.renderer.click(x: 12, y: 9)
        #expect(scene.recorder.intents == [.click(ref: 4)])
        // A heading is context: it takes no focus.
        await scene.renderer.click(x: 12, y: 5)
        await scene.renderer.shutdown()
        #expect(scene.store.state.focusedRowID == "@e4")
    }

    @Test func toolbarLabelsAreClickable() async {
        let scene = await TUIScene.start(.humanControl, size: Self.wide)
        await scene.renderer.press(.escape)
        await scene.renderer.click(x: 0, y: 1)
        await scene.renderer.click(x: 2, y: 1)
        await scene.renderer.click(x: 4, y: 1)
        // The chip of the second tab.
        await scene.renderer.click(x: 26, y: 0)
        #expect(scene.recorder.intents == [.back, .forward, .reload, .switchTab(TUIFixtures.tab(2))])
        await scene.renderer.click(x: 116, y: 1)
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(scene.store.state.mode == .pixel)
        #expect(text.contains("┌─ Page (pixel) "))
        #expect(scene.recorder.intents.suffix(2) == [.setMode(.pixel), .pixelViewport(cols: 118, rows: 34)])
    }

    @Test func pixelModeTogglesWithTheKeyboardAndStopsShowingTheFrame() async {
        let scene = await TUIScene.start(.pixel, size: Self.wide)
        await scene.renderer.type("p")
        let text = await scene.renderer.text
        let placements = await scene.renderer.buffer.kittyPlacements
        await scene.renderer.shutdown()
        #expect(scene.store.state.mode == .semantic)
        #expect(scene.store.state.pixel == nil)
        #expect(placements.isEmpty)
        #expect(text.contains("┌─ Page (semantic) "))
        #expect(scene.recorder.intents.last == .setMode(.semantic))
    }
}

/// Keys that arrive faster than focus moves: a paste, or a person who types ahead.
@Suite struct TypeAheadTests {
    private static func keys(_ text: String) -> [TerminalEvent] {
        text.map { .key(KeyPress(key: $0 == " " ? .space : .character($0))) }
    }

    /// The key that opens the input and the text for it arrive in one read. No character may run as a
    /// command, and the text must arrive in the order it was typed.
    @Test func textTypedBeforeTheFieldHasTheKeyboardStaysInOrder() async {
        var state = TUIFixtures.state(.humanControl)
        state.cancelPrompt()
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        let ahead = [.key(KeyPress(key: .return))] + Self.keys("qtp G")
        await scene.renderer.sendWithoutSettling(ahead)
        await scene.renderer.settle()
        await scene.renderer.type("h:r")
        #expect(scene.store.state.promptText == "qtp Gh:r")
        let cells = await scene.renderer.line(39)
        await scene.renderer.press(.delete)
        await scene.renderer.type("j")
        await scene.renderer.press(.return)
        let written = await scene.renderer.writtenText
        await scene.renderer.shutdown()
        #expect(cells.contains(String(repeating: "•", count: 8)))
        #expect(scene.recorder.intents == [.fill(ref: 2, text: Redacted("qtp Gh:j"))])
        #expect(scene.store.state.mode == .semantic)
        #expect(scene.store.state.focusedRowID == "@e2")
        #expect(!written.contains("qtp"))
    }

    /// What the session reports after an input was sent is drawn without another key. Nothing here asks
    /// the renderer to draw: the write alone has to wake it, also after the field that had the keyboard
    /// went away.
    @Test func whatHappensAfterAnInputWasSentIsDrawnWithoutAKey() async {
        var state = TUIFixtures.state(.humanControl)
        state.cancelPrompt()
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        await scene.renderer.press(.return)
        await scene.renderer.type("ab")
        await scene.renderer.press(.return)
        #expect(await scene.renderer.line(39) == "sending input to @e2 [redacted]")
        scene.store.commit { $0.status = "human typed 2 chars into @e2 [redacted]" }
        var line = await scene.renderer.line(39)
        for _ in 0..<400 where line.hasPrefix("sending") {
            try? await Task.sleep(for: .milliseconds(5))
            line = await scene.renderer.line(39)
        }
        await scene.renderer.shutdown()
        #expect(line == "human typed 2 chars into @e2 [redacted]")
    }

    /// The field is on screen but does not have the keyboard yet, so keys still reach the scene. What
    /// they add goes to the end, and what the field takes afterwards goes after that.
    @Test func textThatReachesTheSceneWhileTheFieldIsOpenStaysInOrder() async {
        let scene = await TUIScene.start(.humanControl, size: TUIFixtures.sizes[0])
        await scene.renderer.type("ab")
        for character in "cd" {
            scene.store.commit { _ = $0.handle(KeyPress(key: .character(character))) }
        }
        await scene.renderer.settle()
        await scene.renderer.type("ef")
        scene.store.commit { _ = $0.handle(KeyPress(key: .delete)) }
        await scene.renderer.settle()
        await scene.renderer.type("g")
        await scene.renderer.press(.return)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.fill(ref: 2, text: Redacted("abcdeg"))])
    }

    @Test func aWholeLineTypedAheadRunsAsOneCommand() async {
        let scene = await TUIScene.start(.populated, size: TUIFixtures.sizes[0])
        await scene.renderer.sendWithoutSettling(Self.keys(":pixel") + [.key(KeyPress(key: .return))])
        await scene.renderer.settle()
        await scene.renderer.shutdown()
        #expect(scene.store.state.mode == .pixel)
        #expect(scene.store.state.prompt == .idle)
        #expect(scene.recorder.intents.first == .setMode(.pixel))
    }
}
