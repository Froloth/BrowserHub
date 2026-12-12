import ABCore
import ABProtocol
@testable import ABTUI
import TerminalUI
import Testing

/// Focus mode folds the page tools of an article and keeps the site search in reach (#17); a browser of
/// the person's own starts without logs and without the lease banner (#20).
@Suite struct FocusFoldSearchAndStandaloneTests {
    typealias Fixture = FocusFormFixtures

    static let firstParagraph = "웹 브라우저는 웹 서버에서 정보를 받아 화면에 보여 주고, 사용자가 링크를 따라 다른 문서로 이동하게 하는 응용 소프트웨어이다."

    static func radio(_ name: String, _ number: Int, checked: Bool = false) -> SnapshotNode {
        SnapshotNode(role: "radio", name: name, states: checked ? ["checked"] : [], ref: .element(number))
    }

    static func links(_ names: [String], from first: Int) -> SnapshotNode {
        let items = names.enumerated().map { index, name in
            SnapshotNode(role: "listitem", children: [Fixture.link(name, first + index)])
        }
        return SnapshotNode(role: "navigation", children: [SnapshotNode(role: "list", children: items)])
    }

    /// A Wikipedia-shaped article: a banner with the site search, a navigation of twelve links, and in
    /// the main content the title, the language, page and appearance tools, and then the first paragraph.
    /// `suggestions` adds that many links to the search landmark, so it no longer fits in three lines.
    static func wikipedia(suggestions: Int = 0) -> Snapshot {
        let extra = (0..<suggestions).map { index in
            SnapshotNode(role: "listitem", children: [Fixture.link("제안 \(index)", 6 + index)])
        }
        var search: [SnapshotNode] = [
            SnapshotNode(role: "searchbox", name: "위키백과 검색", ref: .element(4)),
            SnapshotNode(role: "button", name: "검색", ref: .element(5))
        ]
        if !extra.isEmpty { search.append(SnapshotNode(role: "list", children: extra)) }
        let banner = SnapshotNode(
            role: "banner", children: [Fixture.link("위키백과", 1), SnapshotNode(role: "search", children: search)])
        let navigation = links((0..<12).map { "둘러보기 \($0)" }, from: 10)
        let appearance = SnapshotNode(
            role: "complementary",
            children: [
                Fixture.text("외관"), SnapshotNode(role: "button", name: "숨기기", ref: .element(37)),
                Fixture.text("글"), radio("작음", 38), radio("표준", 39, checked: true), radio("큼", 40),
                Fixture.text("너비"), radio("표준", 41, checked: true), radio("넓게", 42),
                Fixture.text("색 (베타)"), radio("자동", 43, checked: true), radio("밝게", 44), radio("어둡게", 45)
            ])
        let main = SnapshotNode(
            role: "main",
            children: [
                SnapshotNode(role: "heading", name: "웹 브라우저", level: 1),
                SnapshotNode(role: "button", name: "145개 언어", ref: .element(30)),
                links(["문서", "토론"], from: 31), links(["읽기", "편집", "역사 보기"], from: 33),
                SnapshotNode(role: "button", name: "도구", ref: .element(36)), appearance,
                SnapshotNode(role: "paragraph", children: [Fixture.text(firstParagraph), Fixture.link("HTML", 60)]),
                SnapshotNode(role: "heading", name: "역사", level: 2),
                SnapshotNode(role: "paragraph", children: [Fixture.text("최초의 웹 브라우저는 1990년에 만들어졌다.")])
            ])
        return Snapshot(
            tab: "t1", url: "https://ko.wikipedia.example/wiki/browser", title: "웹 브라우저", generation: 6,
            nodes: [banner, navigation, main])
    }

    // MARK: - #17 Page tools

    /// AC-17.1: at 132 by 38 the first paragraph is on one of the first fourteen lines of the screen.
    @Test func theFirstParagraphOfAWikipediaShapedArticleIsInTheFirstFourteenLines() async throws {
        let scene = await TUIScene.start(Fixture.state(Self.wikipedia()), size: TerminalSize(width: 132, height: 38))
        let lines = await Fixture.lines(of: scene.renderer)
        await scene.renderer.shutdown()
        let paragraph = try #require(lines.firstIndex { $0.contains("웹 브라우저는 웹 서버에서") }, "\(lines)")
        print("first paragraph on screen line \(paragraph) at 132x38")
        #expect((0..<14).contains(paragraph), "\(lines.prefix(16).joined(separator: "\n"))")
        let text = lines.joined(separator: "\n")
        #expect(text.contains("▸ navigation & toc ("))
        #expect(text.contains("▸ tools & appearance (") && text.contains("lines folded) · m toggle"))
        #expect(!text.contains("(●) [e39] 표준") && !text.contains("145개 언어"))
    }

    @Test func theToolsFoldOpensWithAClickAndFoldsBackWithM() async throws {
        var state = Fixture.state(Self.wikipedia())
        let rows = state.readerRows(width: 120)
        let fold = try #require(rows.first { $0.id == ReaderDocument.toolsFoldID })
        #expect(fold.style == .fold)
        // The title stays above the fold; nothing of the article text is folded.
        #expect(rows.contains { $0.text == "# 웹 브라우저" } && rows.contains { $0.text.contains("[e60]") })
        #expect(!rows.contains { $0.refs.contains(39) })
        let scene = await TUIScene.start(state, size: TerminalSize(width: 132, height: 38))
        let lines = await Fixture.lines(of: scene.renderer)
        let line = try #require(lines.firstIndex { $0.contains("▸ tools & appearance") })
        await scene.renderer.click(x: 6, y: line)
        // Only the tools open: the navigation above stays folded, so the line stays under the pointer.
        #expect(scene.store.state.toolsExpanded && !scene.store.state.chromeExpanded)
        #expect(await Fixture.lines(of: scene.renderer)[line].contains("▾ tools & appearance ("))
        #expect(await scene.renderer.contains("▾ tools & appearance ("))
        #expect(await scene.renderer.contains("(●) [e39] 표준"))
        await scene.renderer.shutdown()
        state.toggleTools()
        #expect(state.readerRows(width: 120).contains { $0.refs.contains(39) })
        _ = state.handle(Fixture.key(.character("m")))
        #expect(state.focusMode && !state.toolsExpanded && !state.chromeExpanded)
        #expect(!state.readerRows(width: 120).contains { $0.refs.contains(39) })
    }

    @Test func tabIntoTheFoldedToolsUnfoldsOnlyThem() {
        var state = Fixture.state(Self.wikipedia())
        state.setReaderViewport(width: 120, height: 30)
        state.focusedRowID = "@e30"
        state.revealReaderLine { $0.refs.contains(30) }
        #expect(state.toolsExpanded && !state.chromeExpanded)
        #expect(state.readerRows(width: 120).contains { $0.refs.contains(30) })
    }

    /// AC-17.3: a form without article text folds none of its controls, and neither does a run with a field.
    @Test func aFormPageFoldsNoControl() {
        let settings = SnapshotNode(
            role: "main",
            children: [SnapshotNode(role: "heading", name: "Settings", level: 1)]
                + (0..<8).map { Self.radio("Option \($0)", 70 + $0) }
                + [Fixture.text("Theme"), SnapshotNode(role: "button", name: "Save", ref: .element(80))])
        for snapshot in [
            TUIFixtures.loginSnapshot(), Fixture.form(),
            Snapshot(tab: "t1", url: "https://a.example/settings", title: "", generation: 1, nodes: [settings])
        ] {
            let document = ReaderDocument(snapshot: snapshot)
            let rows = document.rows(width: 132, focusMode: true, chromeExpanded: false)
            #expect(!rows.contains { $0.id == ReaderDocument.toolsFoldID }, "\(snapshot.url)")
            let refs = Set(document.blocks.flatMap(\.refs))
            #expect(Set(rows.flatMap(\.refs)) == refs, "\(snapshot.url)")
        }
        // A comment field among the controls keeps them in view, even with article text below.
        var withField = Self.wikipedia()
        withField.nodes[2].children.insert(SnapshotNode(role: "textbox", name: "메모", ref: .element(50)), at: 2)
        let rows = ReaderDocument(snapshot: withField).rows(width: 132, focusMode: true, chromeExpanded: false)
        #expect(!rows.contains { $0.id == ReaderDocument.toolsFoldID } && rows.contains { $0.refs.contains(39) })
    }

    // MARK: - #17 Site search

    /// AC-17.2: a compact site search stays above the fold line, and `s` opens its input in one key.
    @Test func aCompactSiteSearchStaysInViewAndSOpensIt() async {
        var state = Fixture.state(Self.wikipedia())
        let rows = state.readerRows(width: 120)
        let fold = rows.firstIndex { $0.id == ReaderDocument.foldID }
        let search = rows.firstIndex { $0.refs.contains(4) }
        #expect(fold != nil && search != nil && search.map { $0 > fold ?? 0 } == true)
        #expect(!rows.contains { $0.refs.contains(10) })
        #expect(state.handle(Fixture.key(.character("s"))) == .handled())
        #expect(state.focusedRowID == "@e4")
        guard case .editor(let editor) = state.prompt else {
            Issue.record("s opened no input: \(state.prompt)")
            return
        }
        #expect(editor.ref == 4 && editor.submitsOnReturn && !state.chromeExpanded && !state.toolsExpanded)
        let scene = await TUIScene.start(Fixture.state(Self.wikipedia()), size: TerminalSize(width: 132, height: 38))
        #expect(await scene.renderer.contains("[e4] 위키백과 검색: ________"))
        await scene.renderer.type("s")
        #expect(await scene.renderer.contains("fill @e4 searchbox \"위키백과 검색\" ▸"))
        await scene.renderer.shutdown()
    }

    @Test func aLargeSiteSearchFoldsAndSUnfoldsIt() {
        var state = Fixture.state(Self.wikipedia(suggestions: 3))
        #expect(!state.readerRows(width: 120).contains { $0.refs.contains(4) })
        _ = state.handle(Fixture.key(.character("s")))
        #expect(state.chromeExpanded && state.focusedRowID == "@e4")
        #expect(state.readerRows(width: 120).contains { $0.refs.contains(4) })
        // Without the lease, `s` only focuses the field and says how to type into it.
        var watching = TUIFixtures.state(.populated)
        _ = watching.admit(.setMode(.reader))
        watching.apply(snapshot: Self.wikipedia())
        _ = watching.handle(Fixture.key(.character("s")))
        #expect(watching.focusedRowID == "@e4" && watching.prompt == .idle)
        #expect(watching.status == "site search @e4 · " + BrowserTUIState.takeoverHint)
        var plain = Fixture.state(Fixture.article())
        _ = plain.handle(Fixture.key(.character("s")))
        #expect(plain.status == "no search box on this page" && plain.prompt == .idle)
        #expect(TUIHelp.lines.contains { $0.hasPrefix("  s ") && $0.contains("site search") })
    }

    // MARK: - #20 Standalone

    static func standalone(width: Int) -> BrowserTUIState {
        var state = Fixture.state(Self.wikipedia())
        state.isStandalone = true
        state.showsLogs = MainPanes.defaultShowsLogs(forWidth: width, hideLogsFlag: false, isStandalone: true)
        return state
    }

    /// AC-20.1: a standalone browser at 132 columns starts without logs and without the lease banner.
    @Test func aStandaloneBrowserStartsWithoutLogsOrBanner() async {
        #expect(!MainPanes.defaultShowsLogs(forWidth: 132, hideLogsFlag: false, isStandalone: true))
        let state = Self.standalone(width: 132)
        #expect(!state.showsLogs && state.banner == nil)
        let scene = await TUIScene.start(state, size: TerminalSize(width: 132, height: 38))
        let text = await scene.renderer.text
        #expect(!text.contains("Action log") && !text.contains("HUMAN CONTROL"), "\(text)")
        await scene.renderer.type("l")
        #expect(await scene.renderer.contains("┌─ Action log "))
        await scene.renderer.shutdown()
    }

    /// AC-20.2: attaching to a session an agent drives keeps the logs from 100 columns on.
    @Test func attachingToASessionKeepsTheLogsAndTheBanner() async {
        #expect(!BrowserTUIState(session: .default).isStandalone)
        for width in [100, 132] {
            #expect(MainPanes.defaultShowsLogs(forWidth: width, hideLogsFlag: false, isStandalone: false))
            #expect(MainPanes.defaultShowsLogs(forWidth: width, hideLogsFlag: false))
        }
        var state = Fixture.state(Self.wikipedia())
        state.showsLogs = MainPanes.defaultShowsLogs(forWidth: 132, hideLogsFlag: false)
        let scene = await TUIScene.start(state, size: TerminalSize(width: 132, height: 38))
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("┌─ Action log ") && text.contains("HUMAN CONTROL: you drive this session"))
    }

    /// AC-20.3: a request for a person, a gate, another holder or a lost connection keeps the banner.
    @Test func theBannerStaysForEverythingButAStandaloneLease() async {
        let held = TUILease(state: .humanControl, isHeldHere: true)
        #expect(BrowserTUIState.banner(connection: .connected, lease: held, isStandalone: true) == nil)
        #expect(BrowserTUIState.banner(connection: .connected, lease: held)?.tone == .human)
        let gate = GateInfo(kind: .captcha, marker: "data-ab-gate", tab: .first)
        let connected: [(TUILease, TUITone)] = [
            (TUILease(state: .handoffRequested, gate: gate), .warning),
            (TUILease(state: .humanControl, isHeldHere: true, gate: gate), .human),
            (TUILease(state: .humanControl, isHeldHere: false), .warning)
        ]
        for (lease, tone) in connected {
            #expect(BrowserTUIState.banner(connection: .connected, lease: lease, isStandalone: true)?.tone == tone)
        }
        let unsettled: [(TUIConnection, TUITone)] = [(.disconnected("daemon gone"), .failure), (.connecting, .human)]
        for (connection, tone) in unsettled {
            #expect(BrowserTUIState.banner(connection: connection, lease: held, isStandalone: true)?.tone == tone)
        }
        var gated = Self.standalone(width: 132)
        var requested = TUIFixtures.event(.controlRequested, seq: 40, text: "gateDetected: captcha")
        requested.gate = gate
        _ = gated.apply(event: requested)
        let scene = await TUIScene.start(gated, size: TerminalSize(width: 132, height: 38))
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("▌ human_required: captcha gate · press t to take over"), "\(text)")
    }
}
