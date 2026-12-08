import ABCore
import ABProtocol
import ABTUI
import TerminalUI
import Testing

/// Reader scrolling apart from `@eN` focus (#5), and lines with several links: the focused one, the
/// link a search lands on, and hint codes in place of the marks (#6).
@Suite struct ReaderScrollAndMultiLinkTests {
    static func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> TerminalUI.KeyPress {
        TerminalUI.KeyPress(key: key, modifiers: modifiers)
    }

    static func text(_ name: String) -> SnapshotNode {
        SnapshotNode(role: "text", name: name)
    }

    /// Forty list lines; the only element, `@e1`, is on line 28. A page of thirty lines would end at top
    /// line 14 in a pane of 16, so it could not show a full page step of 15.
    static func longPage() -> Snapshot {
        var items = (0..<28).map { text("Line \($0)") }
        items.append(SnapshotNode(role: "listitem", children: [text("Go"), SnapshotNode(
            role: "link", name: "more", ref: .element(1))]))
        items += (29..<40).map { text("Line \($0)") }
        let nodes = [SnapshotNode(role: "list", children: items)]
        return Snapshot(tab: "t1", url: "https://long.example/", title: "Long", generation: 2, nodes: nodes)
    }

    /// One paragraph of three navigation links.
    static func navigation() -> Snapshot {
        let nodes = [
            SnapshotNode(role: "paragraph", children: [
                SnapshotNode(role: "link", name: "Home", ref: .element(1)), text("|"),
                SnapshotNode(role: "link", name: "About us", ref: .element(2)), text("|"),
                SnapshotNode(role: "link", name: "Contact", ref: .element(3))
            ]),
            SnapshotNode(role: "paragraph", children: [
                SnapshotNode(role: "link", name: "Docs", ref: .element(4)), text("and trailing words")
            ]),
            SnapshotNode(role: "button", name: "Send", ref: .element(5))
        ]
        return Snapshot(tab: "t1", url: "https://nav.example/", title: "Nav", generation: 3, nodes: nodes)
    }

    static func reader(_ snapshot: Snapshot, lease: Bool = false) -> BrowserTUIState {
        var state = TUIFixtures.state(.populated)
        if lease { TUIFixtures.takeControl(of: &state) }
        state.showsLogs = false
        _ = state.admit(.setMode(.reader))
        state.apply(snapshot: snapshot)
        return state
    }

    // MARK: - #5 Keys

    @Test func readerKeysScrollThePageAndTabMovesFocus() {
        var state = Self.reader(Self.longPage(), lease: true)
        state.setReaderViewport(width: 80, height: 16)
        #expect(state.readerLineCount == 40 && state.readerMaxScrollTop == 24)
        let steps: [(TerminalUI.KeyPress, Int)] = [
            (Self.key(.character("j")), 1), (Self.key(.downArrow), 2), (Self.key(.character("k")), 1),
            (Self.key(.upArrow), 0), (Self.key(.space), 15), (Self.key(.space, .shift), 0),
            (Self.key(.pageDown), 15), (Self.key(.pageUp), 0), (Self.key(.character("d"), .control), 8),
            (Self.key(.character("u"), .control), 0), (Self.key(.character("G"), .shift), 24),
            (Self.key(.character("g")), 0), (Self.key(.end), 24), (Self.key(.home), 0)
        ]
        for (press, top) in steps {
            #expect(state.handle(press) == .handled(), "\(press)")
            #expect(state.readerScrollTop == top, "\(press)")
        }
        #expect(state.focusedRowID == nil)
        #expect(state.handle(Self.key(.tab)) == .handled())
        #expect(state.focusedRowID == "@e1" && state.readerScrollTop == 13)
        #expect(state.handle(Self.key(.return)) == .handled([.click(ref: 1)]))
        #expect(state.handle(Self.key(.tab, .shift)) == .handled() && state.focusedRowID == "@e1")
        // The semantic view keeps its keys: j moves focus and Space activates.
        _ = state.admit(.setMode(.semantic))
        state.focusedRowID = nil
        _ = state.handle(Self.key(.character("j")))
        #expect(state.focusedRowID == "@e1")
        #expect(state.handle(Self.key(.space)) == .handled([.click(ref: 1)]))
    }

    /// `g` puts line 0 at the top even when focus moved the pane while the top line was already 0, and
    /// Space pages by the pane height less one without a click.
    @Test func theReaderPaneScrollsByPagesAndBackToTheTop() async {
        let scene = await TUIScene.start(Self.reader(Self.longPage()), size: TerminalSize(width: 80, height: 21))
        #expect(scene.store.state.readerViewportHeight == 16)
        #expect(await scene.renderer.line(3).contains("• Line 0"))
        await scene.renderer.press(.tab)
        let focused = await scene.renderer.line(3)
        #expect(await scene.renderer.contains("▸ • Go more [e1]"))
        await scene.renderer.type("g")
        let top = await scene.renderer.line(3)
        await scene.renderer.press(.space)
        let paged = await scene.renderer.line(3)
        await scene.renderer.type("G")
        let bottom = await scene.renderer.line(3)
        await scene.renderer.shutdown()
        #expect(focused.contains("• Line 13"), "\(focused)")
        #expect(top.contains("• Line 0"), "\(top)")
        #expect(paged.contains("• Line 15"), "\(paged)")
        #expect(bottom.contains("• Line 24"), "\(bottom)")
        #expect(scene.recorder.intents.isEmpty)
    }

    // MARK: - #6 Several links on a line

    @Test func onlyTheFocusedLinkOfALineIsHighlighted() async {
        var state = Self.reader(Self.navigation())
        state.focusedRowID = "@e2"
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        let buffer = await scene.renderer.buffer
        let lines = await scene.renderer.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        await scene.renderer.shutdown()
        guard let rowIndex = lines.firstIndex(where: { $0.contains("About us") }) else {
            Issue.record("the navigation line is not drawn")
            return
        }
        let row = lines[rowIndex]
        func columns(_ fragment: String) -> Range<Int> {
            guard let range = row.firstRange(of: fragment) else { return 0..<0 }
            let start = row.distance(from: row.startIndex, to: range.lowerBound)
            return start..<(start + fragment.count)
        }
        let about = columns("About us [e2]")
        #expect(!about.isEmpty)
        #expect(row.contains("▸ Home [e1] | About us [e2] | Contact [e3]"))
        #expect(about.allSatisfy { buffer[$0, rowIndex].foreground == TUITheme.accent })
        #expect(about.allSatisfy { buffer[$0, rowIndex].modifiers.contains(.bold) })
        for other in [columns("Home [e1]"), columns("Contact [e3]")] {
            #expect(other.allSatisfy { buffer[$0, rowIndex].foreground != TUITheme.accent })
            #expect(other.allSatisfy { !buffer[$0, rowIndex].modifiers.contains(.bold) })
        }
    }

    @Test func aSearchLandsOnTheLinkItMatched() {
        var state = Self.reader(Self.navigation())
        _ = state.search("contact")
        #expect(state.focusedRowID == "@e3")
        _ = state.search("ABOUT")
        #expect(state.focusedRowID == "@e2")
        _ = state.search("home")
        #expect(state.focusedRowID == "@e1")
        // No mark after the match: the first element of the block.
        _ = state.search("trailing")
        #expect(state.focusedRowID == "@e4")
    }

    @Test func hintCodesTakeThePlaceOfTheMarks() async {
        var state = Self.reader(Self.navigation(), lease: true)
        #expect(state.handle(Self.key(.character("f"))) == .handled())
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(text.contains("│  Home [a] | About us [s] | Contact [d]"), "\(text)")
        #expect(text.contains("│  Docs [f] and trailing words"))
        #expect(text.contains("│  [ Send · g ]"))
        #expect(!text.contains("[e1]") && !text.contains("[a] Home"))
    }

    /// With 729 elements every code has three letters. A line may grow by two columns at most.
    @Test(arguments: [40, 80, 120])
    func hintCodesKeepALineWithinTheMeasure(_ width: Int) {
        let refs = Array(1...729)
        let words = refs.map { $0.isMultiple(of: 7) ? "[ Go · e\($0) ]" : "w\($0) [e\($0)]" }
        let block = ReaderBlock(id: "b0", kind: .prose, text: words.joined(separator: " | "), refs: refs)
        let codes = BrowserTUIState.hintCodes(count: refs.count)
        let hints = zip(codes, refs).map { TUIHint(code: $0, ref: $1) }
        let measure = ReaderDocument.measure(for: width)
        let rows = ReaderDocument(blocks: [block]).rows(width: width)
        for row in rows {
            let drawn = ReaderLineRenderer.text(row.text, refs: row.refs, focused: nil, hints: hints).content
            #expect(GraphemeWidth.width(of: drawn) <= measure + 2, "\(drawn)")
            #expect(!drawn.contains("[e"), "\(drawn)")
        }
        let crowded = "a [e1] b [e2] c [e3] d [e4]"
        let compact = ReaderLineRenderer.text(crowded, refs: [1, 2, 3, 4], focused: nil, hints: Array(hints.prefix(4)))
        #expect(compact.content == "a aaa b aas c aad d aaf")
    }
}
