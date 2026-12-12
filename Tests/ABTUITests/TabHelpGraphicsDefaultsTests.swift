import ABCore
import ABProtocol
@testable import ABTUI
import TerminalUI
import Testing

/// The state a test starts from and the keys it sends.
private enum Given {
    static let narrow = TerminalSize(width: 80, height: 24)
    static let control = EventModifiers.control
    static let ctrlL = TerminalUI.KeyPress(key: .character("l"), modifiers: .control)

    static func submit(_ line: String, in state: inout BrowserTUIState) -> [BrowserTUIIntent] {
        state.prompt = .command
        state.promptText = line
        return state.submitPrompt()
    }

    static func held(_ scenario: TUIScenario = .populated) -> BrowserTUIState {
        var state = TUIFixtures.state(scenario)
        TUIFixtures.takeControl(of: &state)
        state.status = ""
        return state
    }
}

/// `:tab new` and `:tab close`: parsed, held back without the lease, sent as human input.
@Suite struct TabCommandTests {

    @Test func theTabCommandAcceptsItsFiveForms() throws {
        let url = try PageURL(parsing: "https://example.com")
        let cases: [(String, BrowserTUIIntent)] = [
            ("tab t2", .switchTab(TUIFixtures.tab(2))),
            ("tab new", .newTab(url: nil)),
            ("tab new example.com", .newTab(url: url)),
            ("tab  NEW   https://example.com ", .newTab(url: url)),
            ("tab close", .closeTab(nil)),
            ("tab close t2", .closeTab(TUIFixtures.tab(2)))
        ]
        for (line, intent) in cases {
            #expect(TUICommandLine.parse(line, rows: []) == .intent(intent), "\(line)")
        }
    }

    @Test func everyOtherTabShapeShowsTheUsage() {
        let usage = TUICommandOutcome.failure(TUICommandLine.tabUsage)
        #expect(TUICommandLine.tabUsage == "usage: tab tN | tab new [url] | tab close [tN]")
        for line in ["tab", "tab x9", "tab t2 t3", "tab close x9", "tab close t1 t2", "tab new a b", "tab open t2"] {
            #expect(TUICommandLine.parse(line, rows: []) == usage, "\(line)")
        }
        #expect(TUICommandLine.parse("tab new ftp://example.com", rows: []) == .failure("not an http or https URL"))
    }

    @Test func tabActionsNeedTheLease() {
        #expect(BrowserTUIIntent.newTab(url: nil).needsLease)
        #expect(BrowserTUIIntent.closeTab(nil).needsLease)
        var watching = TUIFixtures.state(.populated)
        #expect(Given.submit("tab new", in: &watching).isEmpty)
        #expect(watching.status == BrowserTUIState.takeoverHint)
        #expect(Given.submit("tab close t2", in: &watching).isEmpty)
        #expect(watching.status == BrowserTUIState.takeoverHint)

        var driving = Given.held()
        #expect(Given.submit("tab new", in: &driving) == [.newTab(url: nil)])
        #expect(Given.submit("tab close", in: &driving) == [.closeTab(nil)])
        #expect(Given.submit("tab close t2", in: &driving) == [.closeTab(TUIFixtures.tab(2))])
        #expect(driving.status.isEmpty)
    }

    @Test func tabActionsBecomeValidHumanInputsThatNameNoURL() throws {
        let url = try PageURL(parsing: "https://secret.example/private?token=1")
        let opened = try #require(BrowserTUIIntent.newTab(url: url).humanInput(session: .default, owner: .cli))
        #expect(opened.action == .tabNew && opened.url == url && opened.tab == nil)
        let closed = try #require(
            BrowserTUIIntent.closeTab(TUIFixtures.tab(2)).humanInput(session: .default, owner: .cli))
        #expect(closed.action == .tabClose && closed.tab == TUIFixtures.tab(2))
        let active = try #require(BrowserTUIIntent.closeTab(nil).humanInput(session: .default, owner: .cli))
        #expect(active.action == .tabClose && active.tab == nil)
        for params in [opened, closed, active] {
            #expect(throws: Never.self) { try params.validated() }
            try CommandCatalog.validate(try JSONValue(encoding: params), for: .controlHumanInput)
        }
        #expect(opened.redactedSummary == "human opened a tab")
        #expect(closed.redactedSummary == "human closed t2")
        #expect(active.redactedSummary == "human closed the active tab")
        var withTarget = closed
        withTarget.target = .elementRef(1)
        #expect(throws: ABError.self) { try withTarget.validated() }
    }

    @Test func closingTheLastTabFailsInTheStatusAndTheSceneStays() {
        var state = Given.held()
        state.apply(tabs: [TabInfo(id: .first, url: TUIFixtures.loginURL, title: "Sign in", active: true)])
        #expect(Given.submit("tab close", in: &state) == [.closeTab(nil)])
        state.apply(failure: ABError(.actionFailed, "cannot close the last tab in a session"))
        #expect(state.connection == .connected)
        #expect(state.tabs.count == 1)
        #expect(state.status.contains("cannot close the last tab in a session"))
    }

}

/// The help overlay, the empty command line and the prompt hints at 80 and 132 columns.
@Suite struct HelpOverlayTests {

    @Test func questionMarkOpensTheHelpAndEscapeQuestionMarkOrQCloseIt() {
        var state = TUIFixtures.state(.populated)
        state.status = "something earlier"
        for close in [TerminalUI.KeyPress(key: .escape), .init(key: .character("?")), .init(key: .character("q"))] {
            #expect(state.handle(.init(key: .character("?"))) == .handled())
            #expect(state.isShowingHelp && state.helpScrollTop == 0 && state.status.isEmpty)
            #expect(state.handle(close) == .handled())
            #expect(!state.isShowingHelp)
        }
        #expect(Given.submit("help", in: &state).isEmpty)
        #expect(state.isShowingHelp)
        #expect(TUICommandLine.parse("help me", rows: []) == .failure("help takes no argument"))
    }

    @Test func theHelpScrollsAndSwallowsEveryOtherKey() {
        var state = Given.held()
        state.focusedRowID = "@e2"
        state.openHelp()
        state.setHelpViewport(height: 10)
        let page = 9
        let steps: [(TerminalUI.KeyPress, Int)] = [
            (.init(key: .character("j")), 1), (.init(key: .downArrow), 2), (.init(key: .pageDown), 2 + page),
            (.init(key: .space), 2 + 2 * page), (.init(key: .space, modifiers: .shift), 2 + page),
            (.init(key: .pageUp), 2), (.init(key: .character("k")), 1), (.init(key: .upArrow), 0),
            (.init(key: .upArrow), 0), (.init(key: .character("G")), state.helpMaxScrollTop),
            (.init(key: .downArrow), state.helpMaxScrollTop), (.init(key: .character("g")), 0),
            (.init(key: .end), state.helpMaxScrollTop), (.init(key: .home), 0)
        ]
        for (press, top) in steps {
            #expect(state.handle(press) == .handled())
            #expect(state.helpScrollTop == top, "\(press)")
        }
        let others: [TerminalUI.KeyPress] = [
            .init(key: .character("t")), .init(key: .character(":")), .init(key: .character("o")), .init(key: .return),
            .init(key: .character("1")), .init(key: .character("d"), modifiers: Given.control), .init(key: .tab)
        ]
        for press in others {
            #expect(state.handle(press) == .handled(), "\(press)")
        }
        #expect(state.isShowingHelp && state.prompt == .idle && state.focusedRowID == "@e2")
        #expect(state.helpMaxScrollTop == TUIHelp.lines.count - 10)
    }

    @Test func theHelpListsEveryKeyAndEveryCommandVerb() {
        let help = TUIHelp.lines.joined(separator: "\n")
        let keys = [
            "?", ":", "o", "q", "t  h", "r  R", "[  ]", "1-9", "v ", "p ", "l ", "/  n  N", "f ", "Ctrl+L", "Esc",
            "Space  PgDn", "Shift+Space  PgUp", "Ctrl+D  Ctrl+U", "Tab  Shift+Tab", "j  k", "g  G", "Return", "i ",
            "Ctrl+]"
        ]
        for key in keys {
            #expect(help.contains("  \(key)"), "\(key)")
        }
        let verbs = [
            "q", "quit", "exit", "t", "takeover", "h", "handback", "open", "goto", "back", "forward", "reload",
            "click", "fill", "type", "press", "tab", "semantic", "reader", "pixel", "logs", "find", "graphics", "r",
            "refresh", "snapshot", "help"
        ]
        let commands = TUIHelp.lines.drop { !$0.hasPrefix("Commands") }.joined(separator: " ")
        for verb in verbs {
            #expect(commands.contains(" \(verb) "), "\(verb)")
            let outcome = TUICommandLine.parse(verb, rows: [])
            if case .failure(let message) = outcome { #expect(!message.hasPrefix("unknown command"), "\(verb)") }
        }
        for form in ["tab tN", "tab new [url]", "tab close [tN]", "graphics kitty [--force]", "graphics half-block"] {
            #expect(commands.contains(form), "\(form)")
        }
        #expect(TUIHelp.lines.allSatisfy { GraphemeWidth.width(of: $0) <= 76 })
    }

    @Test func anEmptyCommandLineSaysWhatToTypeInOneShortLine() {
        var state = TUIFixtures.state(.populated)
        #expect(Given.submit("   ", in: &state).isEmpty)
        #expect(state.status == "type a command or :help (? for keys)")
        #expect(GraphemeWidth.width(of: state.status) <= 48)
        #expect(TUICommandLine.parse("nope", rows: []) == .failure("unknown command nope · :help lists commands"))
    }

    @Test func thePromptHintsFitTheWidthAndNameLogsAndHelp() {
        for mode in [BrowserTUIMode.semantic, .reader] {
            let compact = PromptBar.hints(for: mode, width: 80)
            let wide = PromptBar.hints(for: mode, width: 132)
            let expectedWide = mode == .reader ? PromptBar.wideReaderHints : PromptBar.wideHints
            #expect(compact == PromptBar.compactHints && wide == expectedWide)
            #expect(GraphemeWidth.width(of: compact) <= 80 && GraphemeWidth.width(of: wide) <= 100)
            for bar in [compact, wide] {
                #expect(bar.contains("l logs") && bar.contains("? help") && bar.hasSuffix("q quit"))
            }
        }
        let compactPixel = PromptBar.hints(for: .pixel, width: 99)
        let widePixel = PromptBar.hints(for: .pixel, width: 100)
        #expect(compactPixel == PromptBar.compactPixelHints && widePixel == PromptBar.widePixelHints)
        #expect(GraphemeWidth.width(of: compactPixel) <= 80 && GraphemeWidth.width(of: widePixel) <= 132)
        #expect(compactPixel.contains("? help") && widePixel.contains("? help"))
    }

    @Test(arguments: [Given.narrow, TerminalSize(width: 132, height: 40)])
    func theSceneShowsTheHintsAndTheHelpOverlay(_ size: TerminalSize) async {
        var state = TUIFixtures.state(.populated)
        state.status = ""
        let scene = await TUIScene.start(state, size: size)
        let last = await scene.renderer.line(size.height - 1)
        #expect(last.contains("? help") && last.contains("l logs") && !last.contains("…"))
        await scene.renderer.type("?")
        #expect(await scene.renderer.contains("┌─ Help · j/k scroll · ? or Esc closes"))
        #expect(await scene.renderer.contains("Keys"))
        #expect(!(await scene.renderer.contains("┌─ Page (semantic)")))
        await scene.renderer.type("q")
        #expect(await scene.renderer.contains("┌─ Page (semantic)"))
        await scene.renderer.type(":")
        await scene.renderer.press(.return)
        #expect(await scene.renderer.line(size.height - 1) == TUICommandLine.emptyCommandHint)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents.isEmpty)
    }

    @Test func theHelpOverlayKeepsItsTopInsideTheLines() {
        var state = BrowserTUIState(session: .default)
        state.openHelp()
        state.setHelpViewport(height: 5)
        _ = state.handle(.init(key: .end))
        #expect(state.helpScrollTop == TUIHelp.lines.count - 5)
        state.setHelpViewport(height: 500)
        #expect(state.helpScrollTop == 0 && state.helpMaxScrollTop == 0)
        state.setHelpViewport(height: 0)
        #expect(state.helpViewportHeight == 1)
    }
}

/// `:graphics kitty` on a terminal without Kitty images, and `Ctrl+L`.
@Suite struct GraphicsAndRedrawTests {

    @Test func theGraphicsCommandAcceptsKittyForceAndHalfBlocks() {
        let cases: [(String, TUICommandOutcome)] = [
            ("graphics kitty", .graphics(.kitty, force: false)),
            ("graphics KITTY --force", .graphics(.kitty, force: true)),
            ("graphics half-block", .graphics(.halfBlock, force: false)),
            ("graphics half", .graphics(.halfBlock, force: false)),
            ("graphics halfblock", .graphics(.halfBlock, force: false))
        ]
        for (line, outcome) in cases {
            #expect(TUICommandLine.parse(line, rows: []) == outcome, "\(line)")
        }
        let usage = TUICommandOutcome.failure("usage: graphics kitty [--force] | half-block")
        let invalid = [
            "graphics", "graphics sixel", "graphics kitty --forse", "graphics half-block --force",
            "graphics kitty --force now"
        ]
        for line in invalid {
            #expect(TUICommandLine.parse(line, rows: []) == usage, "\(line)")
        }
    }

    @Test func kittyOnATerminalWithoutItNeedsForce() {
        var state = Given.held(.pixel)
        state.detectedGraphics = .halfBlock
        _ = state.setGraphics(.halfBlock)
        #expect(Given.submit("graphics kitty", in: &state).isEmpty)
        #expect(state.graphics == .halfBlock)
        #expect(state.status == BrowserTUIState.kittyUnsupportedWarning)
        #expect(state.status.contains("--force") && GraphemeWidth.width(of: state.status) <= 80)
        #expect(Given.submit("graphics kitty --force", in: &state) == [.setGraphics(.kitty)])
        #expect(state.graphics == .kitty)
    }

    @Test func kittyOnAKittyTerminalSwitchesAtOnce() {
        var state = Given.held(.pixel)
        _ = state.setGraphics(.halfBlock)
        #expect(state.detectedGraphics == .kitty)
        #expect(Given.submit("graphics kitty", in: &state) == [.setGraphics(.kitty)])
        #expect(state.graphics == .kitty)
    }

    @Test func controlLRedrawsInEveryPromptButPixelInsert() {
        #expect(!BrowserTUIIntent.redraw.needsLease)
        var states: [BrowserTUIState] = []
        for scenario in [TUIScenario.populated, .reader, .pixel] {
            states.append(Given.held(scenario))
        }
        let editor = TUIEditor(ref: 1, label: "x", kind: .fill, isSecure: false)
        for prompt in [TUIPrompt.command, .search, .hint, .editor(editor)] {
            var state = Given.held()
            state.prompt = prompt
            states.append(state)
        }
        var help = Given.held()
        help.openHelp()
        states.append(help)
        for var state in states {
            let before = state.prompt
            #expect(state.handle(Given.ctrlL) == .handled([.redraw]), "\(before)")
            #expect(state.prompt == before && state.promptText.isEmpty)
        }
        var insert = Given.held(.pixel)
        _ = insert.handle(.init(key: .character("i")))
        #expect(insert.prompt == .pixelInsert)
        #expect(insert.handle(Given.ctrlL) == .handled([.press(key: "Control+l", ref: nil)]))
    }

    @Test func controlLThroughTheSceneRepaintsTheWholeTerminalAndSendsNothing() async {
        let scene = await TUIScene.start(TUIFixtures.state(.populated), size: Given.narrow)
        let before = await scene.renderer.writtenFrames.count
        await scene.renderer.press(.character("l"), modifiers: .control)
        await scene.renderer.settle()
        let frames = await scene.renderer.writtenFrames
        #expect(frames.count > before)
        let written = frames.dropFirst(before).compactMap { String(validating: $0, as: UTF8.self) }
        let repaints = written.filter { $0.contains("\u{1B}[2J") }
        #expect(!repaints.isEmpty)
        #expect(scene.store.state.showsLogs)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents.isEmpty)
    }

}

/// The logs by terminal width, and the view `tui` starts in without `--mode`.
@Suite struct LaunchDefaultsTests {

    @Test func theLogsStartShownFromOneHundredColumns() {
        #expect(MainPanes.minimumWidthForLogs == 64)
        #expect(MainPanes.defaultAutoShowLogsWidth == 100)
        for width in [63, 64, 80, 99] {
            #expect(!MainPanes.defaultShowsLogs(forWidth: width, hideLogsFlag: false), "\(width)")
        }
        for width in [100, 120, 132] {
            #expect(MainPanes.defaultShowsLogs(forWidth: width, hideLogsFlag: false), "\(width)")
            #expect(!MainPanes.defaultShowsLogs(forWidth: width, hideLogsFlag: true), "\(width) --hide-logs")
        }
    }

    @Test func eightyColumnsStartWithoutLogsAndLShowsThem() async {
        var state = TUIFixtures.state(.populated)
        state.showsLogs = MainPanes.defaultShowsLogs(forWidth: 80, hideLogsFlag: false)
        let scene = await TUIScene.start(state, size: Given.narrow)
        #expect(!(await scene.renderer.contains("┌─ Action log ")))
        await scene.renderer.type("l")
        #expect(await scene.renderer.contains("┌─ Action log "))
        await scene.renderer.shutdown()
    }

    @Test func belowSixtyFourColumnsTheLogsStayHiddenEvenWhenAskedFor() async {
        var state = TUIFixtures.state(.populated)
        state.showsLogs = true
        let scene = await TUIScene.start(state, size: TerminalSize(width: 63, height: 24))
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("┌─ Page (semantic)"))
        #expect(!text.contains("Action log") && !text.contains("┌─ Console"))
    }

    @Test func theStartModeFollowsTheFourCaseMatrix() {
        let attach = { (takeover: Bool, headed: Bool) in
            BrowserTUIMode.defaultMode(hasURL: false, sessionExists: true, takeover: takeover, headed: headed)
        }
        // Watching a running session: the tree. Attaching with --takeover or --headed: the reader.
        #expect(attach(false, false) == .semantic)
        #expect(attach(true, false) == .reader)
        #expect(attach(false, true) == .reader)
        #expect(attach(true, true) == .reader)
        // A URL, or no session yet: the reader, whatever else is asked.
        for takeover in [false, true] {
            for headed in [false, true] {
                for (hasURL, exists) in [(true, true), (true, false), (false, false)] {
                    let mode = BrowserTUIMode.defaultMode(
                        hasURL: hasURL, sessionExists: exists, takeover: takeover, headed: headed)
                    #expect(mode == .reader, "\(hasURL) \(exists) \(takeover) \(headed)")
                }
            }
        }
    }
}
