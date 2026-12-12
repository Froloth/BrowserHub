import ABCore
import ABProtocol
@testable import ABTUI
import TerminalUI
import Testing

/// Linked images in reader slots (#16), the pixel hints after a status (#18), the drawer header of an
/// unnamed textarea (#19), and the wheel position kept in the reader state (#21).
@Suite struct ChromeUXPolishAndWheelSyncTests {
    typealias Fixture = FocusFormFixtures

    static let anchor = "AFTER_LINKED_IMAGE"
    static let size = TerminalSize(width: 100, height: 40)

    /// `<a href><img alt="Browser screenshot"></a>` between a paragraph and the sentinel paragraph.
    static func linkedImagePage(link: String = "", image: String = "Browser screenshot") -> Snapshot {
        let nodes = [
            SnapshotNode(role: "paragraph", children: [Fixture.text("A web browser shows pages from the web.")]),
            SnapshotNode(
                role: "link", name: link, ref: .element(54), children: [SnapshotNode(role: "img", name: image)]),
            SnapshotNode(role: "paragraph", children: [Fixture.text(anchor)])
        ]
        return Snapshot(tab: "t1", url: "https://ko.wiki.example/browser", title: "Browser", generation: 3, nodes: nodes)
    }

    static func render(_ state: BrowserTUIState) async -> (lines: [String], buffer: CellBuffer) {
        let scene = await TUIScene.start(state, size: size)
        let lines = await Fixture.lines(of: scene.renderer)
        let buffer = await scene.renderer.buffer
        await scene.renderer.shutdown()
        return (lines, buffer)
    }

    // MARK: - #16 Linked images

    /// AC-16.1: the link becomes an image slot that keeps the link's `@e54`.
    @Test func aLinkThatIsOnlyAnImageBecomesASlotWithTheLinkRef() {
        let document = ReaderDocument(snapshot: Self.linkedImagePage())
        let image = document.blocks.first { $0.imageSlot != nil }
        #expect(image?.kind == .image && image?.refs == [54])
        #expect(image?.imageSlot == ReaderImageSlotRef(index: 0, alt: "Browser screenshot"))
        #expect(image?.text == "[image: Browser screenshot] [e54]")
        #expect(!document.blocks.contains { $0.kind == .prose && $0.text.contains("[e54]") })
        let rows = document.rows(width: 80, focusMode: true, chromeExpanded: false, imageMode: .auto)
        #expect(rows.first { $0.imageSlot != nil }?.refs == [54])
    }

    /// Chromium names the link after the image, or leaves the image unnamed: the alt falls back in order.
    @Test func theAltComesFromTheImageThenTheLinkThenImage() {
        let echoed = ReaderDocument(snapshot: Self.linkedImagePage(link: "Browser screenshot"))
        #expect(echoed.blocks.compactMap(\.imageSlot?.alt) == ["Browser screenshot"])
        let linkNamed = ReaderDocument(snapshot: Self.linkedImagePage(link: "Screenshot of Firefox", image: ""))
        #expect(linkNamed.blocks.compactMap(\.imageSlot?.alt) == ["Screenshot of Firefox"])
        let unnamed = ReaderDocument(snapshot: Self.linkedImagePage(image: ""))
        #expect(unnamed.blocks.compactMap(\.imageSlot?.alt) == ["image"])
        // The image may sit in a wrapper, and Chromium may echo the alt as text of its own.
        let wrapped = SnapshotNode(
            role: "link", name: "Thumb", ref: .element(7),
            children: [
                SnapshotNode(role: "generic", children: [SnapshotNode(role: "image", name: "Thumb")]),
                Fixture.text("Thumb")
            ])
        #expect(ReaderBuilder.standaloneImageAlt(wrapped) == "Thumb")
    }

    /// AC-16.4: a small icon beside the link's own text stays an inline link.
    @Test func aLinkWithTextBesideAnIconStaysInlineText() {
        let home = SnapshotNode(
            role: "link", name: "Home", ref: .element(3),
            children: [SnapshotNode(role: "img", name: ""), Fixture.text("Home")])
        let iconAlt = SnapshotNode(
            role: "link", name: "Settings", ref: .element(4),
            children: [SnapshotNode(role: "img", name: "gear"), Fixture.text("Settings")])
        let paragraph = SnapshotNode(role: "paragraph", children: [Fixture.text("Go back"), home, iconAlt])
        let document = ReaderDocument(
            snapshot: Snapshot(tab: "t1", url: "https://a.example/", title: "", generation: 1, nodes: [paragraph]))
        #expect(document.blocks.map(\.text) == ["Go back Home [e3] Settings [e4]"])
        #expect(document.blocks.allSatisfy { $0.imageSlot == nil && $0.kind == .prose })
        #expect(ReaderBuilder.standaloneImageAlt(home) == nil && ReaderBuilder.standaloneImageAlt(iconAlt) == nil)
    }

    /// AC-16.2: the text below a linked slot stays on the same line in every state, focused or not, and the
    /// header shows the ref, amber with `▸` while it has focus.
    @Test func aLinkedSlotKeepsEightLinesInEveryStateAndShowsItsRef() async throws {
        let asset = try #require(HybridReaderImageTests.asset())
        var base = Fixture.state(Self.linkedImagePage())
        base.graphics = .kitty
        var halfBlock = base
        halfBlock.readerImages[0] = .ready(asset)
        halfBlock.imageMode = .halfBlock
        var kitty = base
        kitty.readerImages[0] = .ready(asset)
        var failed = base
        failed.readerImages[0] = .failed("outside viewport")
        var focused = base
        focused.focusedRowID = "@e54"
        var rows: [Int?] = []
        var drawn: [(lines: [String], buffer: CellBuffer)] = []
        for state in [base, halfBlock, kitty, failed, focused] {
            let result = await Self.render(state)
            rows.append(result.lines.firstIndex { $0.contains(Self.anchor) })
            drawn.append(result)
        }
        let row = try #require(rows[0])
        #expect(rows == [row, row, row, row, row], "Δ rows: \(rows)")
        #expect(drawn[2].buffer.kittyPlacements.count == 1 && drawn[1].buffer.cells.contains { $0.grapheme == "▀" })
        #expect(drawn[0].lines.contains { $0.contains("▌ ▣ Browser screenshot [e54] · 8-row slot · loading") })
        let header = try #require(drawn[4].lines.firstIndex { $0.contains("▌ ▸ ▣ Browser screenshot [e54]") })
        let buffer = drawn[4].buffer
        let mark = try #require((0..<buffer.size.width).first { buffer[$0, header].grapheme == "▸" })
        #expect(buffer[mark, header].foreground == TUITheme.accent && buffer[mark, header].modifiers.contains(.bold))
        var off = base
        _ = off.setImageMode(.off)
        let collapsed = await Self.render(off)
        #expect(collapsed.lines.contains { $0.contains("▣ [image: Browser screenshot] [e54]") })
        #expect(collapsed.lines.firstIndex { $0.contains(Self.anchor) } == row - (ReaderImageSlot.reservedRows - 1))
    }

    /// AC-16.3: Tab focuses the linked slot and Return follows the link; a click on the slot does the same.
    @Test func tabAndReturnOrAClickOnTheSlotFollowTheLink() async throws {
        var state = Fixture.state(Self.linkedImagePage())
        #expect(state.handle(Fixture.key(.tab)) == .handled() && state.focusedRowID == "@e54")
        #expect(state.handle(Fixture.key(.return)) == .handled([.click(ref: 54)]))
        _ = state.setImageMode(.off)
        state.focusedRowID = nil
        #expect(state.handle(Fixture.key(.tab)) == .handled() && state.focusedRowID == "@e54")
        #expect(state.handle(Fixture.key(.return)) == .handled([.click(ref: 54)]))

        let scene = await TUIScene.start(Fixture.state(Self.linkedImagePage()), size: Self.size)
        let lines = await Fixture.lines(of: scene.renderer)
        let header = try #require(lines.firstIndex { $0.contains("▣ Browser screenshot [e54]") })
        await scene.renderer.click(x: 6, y: header + 3)
        #expect(scene.store.state.focusedRowID == "@e54" && scene.recorder.intents.isEmpty)
        #expect(await scene.renderer.contains("▌ ▸ ▣ Browser screenshot [e54]"))
        await scene.renderer.click(x: 6, y: header)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents == [.click(ref: 54)])
    }

    // MARK: - #18 Pixel hints

    /// AC-18.1: `p` drops the status of the text view, so the pixel key hints show.
    @Test func thePixelViewOpensWithItsKeyHintsInsteadOfAnOldStatus() async {
        var state = Fixture.state(Self.linkedImagePage())
        state.status = "human clicked @e16"
        _ = state.handle(Fixture.key(.character("p")))
        #expect(state.mode == .pixel && state.status.isEmpty)
        var scene = Fixture.state(Self.linkedImagePage())
        scene.status = "human navigated [redacted]"
        let started = await TUIScene.start(scene, size: Self.size)
        await started.renderer.type("p")
        let text = await started.renderer.text
        await started.renderer.shutdown()
        #expect(text.contains(PromptBar.widePixelHints) && !text.contains("human navigated"), "\(text)")
    }

    /// AC-18.2: in the pixel view, `:graphics kitty` still says why it did nothing.
    @Test func theKittyGuardStillShowsInThePixelView() {
        var state = Fixture.state(Self.linkedImagePage())
        state.detectedGraphics = .halfBlock
        state.graphics = .halfBlock
        _ = state.handle(Fixture.key(.character("p")))
        state.prompt = .command
        state.promptText = "graphics kitty"
        #expect(state.submitPrompt().isEmpty)
        #expect(state.mode == .pixel && state.graphics == .halfBlock)
        #expect(state.status == BrowserTUIState.kittyUnsupportedWarning)
    }

    // MARK: - #19 Textarea drawer header

    static let drawerKeys = " · ⏎ newline · Ctrl+⏎ / ^D submit · Esc cancel"

    /// AC-19.1: an unnamed textarea is `textarea (1 line)`, with no empty quotes.
    @Test func anUnnamedTextareaHasNoEmptyQuotesInItsDrawer() async throws {
        let field = SnapshotNode(role: "textbox", name: "", states: [TreeRow.multilineState], ref: .element(19))
        let page = Snapshot(
            tab: "t1", url: "https://forum.example/post", title: "Post", generation: 2,
            nodes: [SnapshotNode(role: "main", children: [field])])
        var state = Fixture.state(page)
        state.focusedRowID = "@e19"
        #expect(state.activateFocusedRow().isEmpty)
        let editor = try #require(state.multilineEditor)
        let header = BrowserTUIState.drawerLines(for: editor, text: state.promptText)[0]
        #expect(header == "▌ [e19] textarea (1 line)" + Self.drawerKeys)
        let bare = TUIEditor(
            ref: 19, label: "textbox", kind: .fill, isSecure: false, role: "textbox", isMultiline: true)
        let twoLines = BrowserTUIState.drawerLines(for: bare, text: "a\nb")[0]
        #expect(twoLines == "▌ [e19] textarea (2 lines)" + Self.drawerKeys)
        let scene = await TUIScene.start(state, size: Self.size)
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("▌ [e19] textarea (1 line) · ⏎ newline") && !text.contains("\"\""), "\(text)")
    }

    /// AC-19.2: a named textarea keeps its name.
    @Test func aNamedTextareaKeepsItsName() {
        let editor = TUIEditor(
            ref: 19, label: "textbox \"댓글 입력\"", kind: .fill, isSecure: false, role: "textbox", isMultiline: true)
        let header = BrowserTUIState.drawerLines(for: editor, text: "첫 줄\n둘째 줄")[0]
        #expect(header == "▌ [e19] 댓글 입력 (textarea · 2 lines)" + Self.drawerKeys)
    }

    // MARK: - #21 Wheel position

    /// Forty paragraphs, one line each, with a blank line between them.
    static func longPage(url: String = "https://long.example/a", word: String = "Line") -> Snapshot {
        let nodes = (0..<40).map { index in
            SnapshotNode(role: "paragraph", children: [Fixture.text("\(word) \(index) of the page")])
        }
        return Snapshot(tab: "t1", url: url, title: "Long", generation: 9, nodes: nodes)
    }

    /// The text of the first line inside the reader pane, under its top border.
    static func firstPaneLine(_ renderer: TestRenderer) async -> String? {
        let lines = await Fixture.lines(of: renderer)
        guard let border = lines.firstIndex(where: { $0.contains("┌─ Page (reader)") }) else { return nil }
        return lines[border + 1]
    }

    /// AC-21.1 and AC-21.2: the wheel moves `readerScrollTop` with the list and asks for no scroll back;
    /// `j` then moves on from where the wheel left the pane.
    @Test func theWheelPositionGoesBackToTheStateAndJMovesOnFromIt() async throws {
        let scene = await TUIScene.start(Fixture.state(Self.longPage()), size: TerminalSize(width: 100, height: 30))
        let rows = scene.store.state.readerRows(width: scene.store.state.readerViewportWidth)
        let revision = scene.store.state.readerScrollRevision
        #expect(scene.store.state.readerScrollTop == 0)
        await scene.renderer.scroll(notches: 2, x: 10, y: 8)
        #expect(scene.store.state.readerScrollTop == 6)
        #expect(scene.store.state.readerScrollRevision == revision)
        #expect(await Self.firstPaneLine(scene.renderer)?.contains(rows[6].text) == true)
        await scene.renderer.scroll(notches: -1, x: 10, y: 8)
        #expect(scene.store.state.readerScrollTop == 3 && scene.store.state.readerScrollRevision == revision)
        await scene.renderer.type("j")
        #expect(scene.store.state.readerScrollTop == 4)
        let line = try #require(await Self.firstPaneLine(scene.renderer))
        #expect(rows[4].text.isEmpty ? !line.contains("Line") : line.contains(rows[4].text), "\(line)")
        await scene.renderer.type("G")
        #expect(scene.store.state.readerScrollTop == scene.store.state.readerMaxScrollTop)
        await scene.renderer.type("g")
        #expect(scene.store.state.readerScrollTop == 0)
        await scene.renderer.shutdown()
    }

    /// AC-21.3: another page puts both the list and `readerScrollTop` back at the first line.
    @Test func anotherPageStartsAtTheTopAfterTheWheel() async {
        let scene = await TUIScene.start(Fixture.state(Self.longPage()), size: TerminalSize(width: 100, height: 30))
        await scene.renderer.scroll(notches: 3, x: 10, y: 8)
        #expect(scene.store.state.readerScrollTop == 9)
        scene.store.commit { $0.apply(snapshot: Self.longPage(url: "https://long.example/b", word: "Next")) }
        await scene.renderer.settle()
        #expect(scene.store.state.readerScrollTop == 0)
        #expect(await Self.firstPaneLine(scene.renderer)?.contains("Next 0 of the page") == true)
        await scene.renderer.shutdown()
    }

    @Test func aReportedTopIsClampedAndTheBottomEchoIsIgnored() {
        var state = Fixture.state(Self.longPage())
        state.setReaderViewport(width: 80, height: 10)
        let revision = state.readerScrollRevision
        state.readerSectionCursor = 2
        state.syncReaderScrollTop(500)
        #expect(state.readerScrollTop == state.readerMaxScrollTop && state.readerSectionCursor == nil)
        state.syncReaderScrollTop(-4)
        #expect(state.readerScrollTop == 0 && state.readerScrollRevision == revision)
        var slots = Fixture.state(HybridReaderImageTests.figurePage())
        slots.setReaderViewport(width: 80, height: 6)
        slots.scrollReaderToBottom()
        let bottom = slots.readerScrollTop
        // The list shows the end of the slot above the top line and reports it: the state stays.
        slots.syncReaderScrollTop(bottom - 1)
        #expect(slots.readerScrollTop == bottom)
    }
}
