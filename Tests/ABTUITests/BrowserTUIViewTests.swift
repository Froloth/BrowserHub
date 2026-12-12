import ABCore
import ABProtocol
import ABTUI
import TerminalUI
import Testing

/// The seven states of the TUI, each at 120x40 and at 80x24.
@Suite struct BrowserTUIViewTests {
    static let matrix: [(TUIScenario, TerminalSize)] = TUIScenario.allCases.flatMap { scenario in
        TUIFixtures.sizes.map { (scenario, $0) }
    }

    @Test(arguments: matrix)
    func everyStateFillsTheTerminalAndNamesTheSession(_ scenario: TUIScenario, _ size: TerminalSize) async {
        let scene = await TUIScene.start(scenario, size: size)
        let buffer = await scene.renderer.buffer
        let header = await scene.renderer.line(0)
        let address = await scene.renderer.line(1)
        await scene.renderer.shutdown()
        #expect(buffer.size == size)
        #expect(header.hasPrefix("● default"))
        #expect(address.hasPrefix("← → ⟳"))
        let chips: [TUIScenario: String] = [.pixel: "[Pixel]", .reader: "[Reader]"]
        #expect(address.contains(chips[scenario] ?? "[Semantic]"))
    }

    @Test(arguments: TUIFixtures.sizes)
    func idleStateSaysThatThePageIsLoading(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.idle, size: size)
        let text = await scene.renderer.text
        let header = await scene.renderer.line(0)
        let address = await scene.renderer.line(1)
        let last = await scene.renderer.line(size.height - 1)
        await scene.renderer.shutdown()
        #expect(header.hasSuffix("browser · AGENT"))
        #expect(address.contains("about:blank"))
        #expect(text.contains("┌─ Page (semantic) "))
        #expect(text.contains("loading the page…"))
        #expect(last.hasSuffix("q quit"))
        #expect(!text.contains("▌"))
    }

    @Test(arguments: TUIFixtures.sizes)
    func populatedStateShowsTabsTreeAndLogs(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.populated, size: size)
        let text = await scene.renderer.text
        let header = await scene.renderer.line(0)
        let address = await scene.renderer.line(1)
        await scene.renderer.shutdown()
        #expect(header.contains("[t1 Sign in] [t2 Guide]"))
        #expect(header.hasSuffix("headless · AGENT"))
        #expect(address.contains(TUIFixtures.loginURL))
        #expect(text.contains("heading \"Sign in\" [level=1]"))
        #expect(text.contains("[e1] textbox \"Email\" = ada@example.test"))
        #expect(text.contains("[e3] checkbox \"Remember me\" [checked]"))
        #expect(text.contains("[e5] link \"Forgot password?\""))
        #expect(text.contains("┌─ Action log "))
        #expect(text.contains("agent click t1"))
        #expect(text.contains("┌─ Console "))
        #expect(text.contains("[warning] slow script"))
        #expect(text.contains("┌─ Network "))
        #expect(text.contains("GET … https://shop.exa"))
        #expect(!text.contains("▌"))
    }

    @Test(arguments: TUIFixtures.sizes)
    func gateStateShowsTheHumanRequiredBanner(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.gate, size: size)
        let header = await scene.renderer.line(0)
        let banner = await scene.renderer.line(2)
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(header.hasSuffix("headless · HUMAN REQUIRED"))
        #expect(banner == "▌ human_required: captcha gate · press t to take over")
        #expect(text.contains("⚠ human_required: ga"))
        #expect(text.contains("[e4] button \"Sign in\""))
    }

    @Test(arguments: TUIFixtures.sizes)
    func humanControlStateEditsThePasswordFieldMasked(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.humanControl, size: size)
        let header = await scene.renderer.line(0)
        let banner = await scene.renderer.line(2)
        let prompt = await scene.renderer.line(size.height - 1)
        let text = await scene.renderer.text
        #expect(header.hasSuffix("headless · HUMAN (you)"))
        #expect(banner == "▌ HUMAN CONTROL: you drive this session · h hands back")
        #expect(text.contains("▸   [e2] textbox \"Password\""))
        #expect(prompt.hasPrefix("fill @e2 textbox \"Password\" ▸"))
        #expect(prompt.hasSuffix("⏎ send · esc cancel"))

        await scene.renderer.type(TUIFixtures.secret)
        let typed = await scene.renderer.line(size.height - 1)
        let cells = await scene.renderer.text
        let written = await scene.renderer.writtenText
        let tree = await scene.renderer.debugTree
        await scene.renderer.shutdown()
        #expect(typed.contains(String(repeating: "•", count: TUIFixtures.secret.count)))
        #expect(scene.store.state.promptText == TUIFixtures.secret)
        for surface in [cells, written, tree] {
            #expect(!surface.contains(TUIFixtures.secret))
            #expect(!surface.contains("hunter2"))
        }
    }

    @Test(arguments: TUIFixtures.sizes)
    func pixelStateDrawsTheFrameInsideItsPane(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.pixel, size: size)
        let text = await scene.renderer.text
        let placements = await scene.renderer.buffer.kittyPlacements
        await scene.renderer.shutdown()
        #expect(text.contains("┌─ Page (pixel) "))
        #expect(!text.contains("Action log"))
        #expect(placements.count == 1)
        // Header, address and banner take three rows and the prompt one; the border takes one cell on
        // every side.
        let pane = TerminalRect(x: 1, y: 4, width: size.width - 2, height: size.height - 6)
        let rect = placements.first?.cellRect ?? .zero
        #expect(rect.origin == pane.origin)
        #expect(rect.width <= pane.width && rect.height <= pane.height)
        #expect(rect.width == pane.width || rect.height == pane.height)
        #expect(placements.first?.image.pixelSize == TerminalSize(width: 400, height: 300))
        #expect(scene.recorder.intents == [.pixelViewport(cols: pane.width, rows: pane.height)])
    }

    @Test(arguments: TUIFixtures.sizes)
    func pixelStateWaitsForTheFirstFrame(_ size: TerminalSize) async {
        var state = TUIFixtures.state(.pixel)
        state.pixel = nil
        let scene = await TUIScene.start(state, size: size)
        let text = await scene.renderer.text
        let placements = await scene.renderer.buffer.kittyPlacements
        await scene.renderer.shutdown()
        #expect(text.contains("waiting for the first frame of the page…"))
        #expect(placements.isEmpty)
    }

    @Test(arguments: TUIFixtures.sizes)
    func disconnectedStateShowsTheErrorBanner(_ size: TerminalSize) async {
        let scene = await TUIScene.start(.disconnected, size: size)
        let banner = await scene.renderer.line(2)
        let prompt = await scene.renderer.line(size.height - 1)
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(banner == "▌ disconnected: the daemon is not running · r retries, q quits")
        #expect(prompt == "daemon_unreachable: the daemon is not running")
        // What was last read stays on screen.
        #expect(text.contains("[e1] textbox \"Email\""))
    }

    @Test func aProtectedFieldNeverShowsAValue() async {
        var snapshot = TUIFixtures.loginSnapshot()
        snapshot.nodes[0].children[2].value = TUIFixtures.secret
        snapshot.nodes[0].children[2].states = [TreeRow.protectedState, TreeRow.filledState]
        var state = TUIFixtures.state(.populated)
        state.apply(snapshot: snapshot)
        let scene = await TUIScene.start(state)
        let text = await scene.renderer.text
        let written = await scene.renderer.writtenText
        await scene.renderer.shutdown()
        #expect(text.contains("[e2] textbox \"Password\" ••••"))
        #expect(!text.contains(TUIFixtures.secret))
        #expect(!written.contains(TUIFixtures.secret))
    }

    @Test func controlCharactersOfAPageNeverReachACell() async {
        var snapshot = TUIFixtures.loginSnapshot()
        snapshot.title = "Sign\u{1B}[2Jin"
        snapshot.nodes[0].children[4].name = "Sign\u{1B}]0;owned\u{07} in\nnow"
        var state = TUIFixtures.state(.populated)
        state.apply(snapshot: snapshot)
        let scene = await TUIScene.start(state)
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("[e4] button \"Sign ]0;owned  in now\""))
        #expect(!text.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 })
    }
}

extension TUIScenario: CustomTestStringConvertible {
    var testDescription: String { rawValue }
}
