import ABCore
import ABTUI
import TerminalUI
import Testing

/// A fragment list and the text the reader must show for it.
struct SpacingCase: Sendable, CustomTestStringConvertible {
    var nodes: [SnapshotNode]
    var expected: String

    var testDescription: String { expected }
}

/// Layout tables and data tables, display-width wrapping, and the spacing around inline punctuation.
@Suite struct ReaderWrappingAndTableTests {
    static let widths = [40, 48, 80, 132]

    static func text(_ name: String) -> SnapshotNode {
        SnapshotNode(role: "text", name: name)
    }

    static func link(_ name: String, _ number: Int) -> SnapshotNode {
        SnapshotNode(role: "link", name: name, ref: .element(number))
    }

    static func snapshot(_ nodes: [SnapshotNode]) -> Snapshot {
        Snapshot(tab: "t1", url: "https://news.example/item", title: "Item", generation: 1, nodes: nodes)
    }

    static func words(_ text: String) -> [String] {
        text.split { $0.isWhitespace }.map(String.init)
    }

    static func proseRows(_ text: String, refs: [Int] = [], width: Int) -> [ReaderRow] {
        ReaderDocument(blocks: [ReaderBlock(id: "b0", kind: .prose, text: text, refs: refs)]).rows(width: width)
    }

    /// Every `[e` starts a whole `[e<digits>]` mark on its own line.
    static func marksAreWhole(_ rows: [ReaderRow]) -> Bool {
        rows.allSatisfy { $0.text.matches(of: /\[e/).count == $0.text.matches(of: /\[e\d+\]/).count }
    }

    static func fits(_ rows: [ReaderRow], width: Int) -> Bool {
        let measure = ReaderDocument.measure(for: width)
        return rows.allSatisfy { GraphemeWidth.width(of: $0.text) <= measure }
    }

    static func solid(_ text: some StringProtocol) -> [Character] {
        text.filter { !$0.isWhitespace }
    }

    // MARK: - Layout tables (#1)

    static let body = "I ran into the same problem last year when we migrated our build system. The root cause was a "
        + "stale cache that nobody had invalidated since the previous release. After clearing it, everything "
        + "worked again, although I would still recommend adding a regression test so the failure does not "
        + "come back."

    /// A Hacker News comment: a table with a vote cell and a text cell.
    static func comment(_ first: Int, _ nested: Int = 0) -> SnapshotNode {
        let votes = SnapshotNode(role: "cell", children: [link("upvote", first)])
        let content = SnapshotNode(role: "cell", children: [
            link("alice", first + 1), text("3 hours ago"), text(body),
            link("example.org/post", first + 2), link("reply", first + 3)
        ])
        var table = SnapshotNode(role: "table", children: [SnapshotNode(role: "row", children: [votes, content])])
        for _ in 0..<nested {
            let wrapper = SnapshotNode(role: "cell", children: [table])
            table = SnapshotNode(role: "table", children: [SnapshotNode(role: "row", children: [wrapper])])
        }
        return table
    }

    static func expectedWords(_ first: Int) -> [String] {
        ["upvote", "[e\(first)]", "alice", "[e\(first + 1)]", "3", "hours", "ago"] + words(body)
            + ["example.org/post", "[e\(first + 2)]", "reply", "[e\(first + 3)]"]
    }

    @Test(arguments: [48, 80, 132])
    func aNestedCommentTableWrapsWithoutLosingWords(_ width: Int) {
        let page = SnapshotNode(role: "table", children: [
            SnapshotNode(role: "row", children: [SnapshotNode(role: "cell", children: [Self.comment(1)])]),
            SnapshotNode(role: "row", children: [SnapshotNode(role: "cell", children: [Self.comment(5, 2)])])
        ])
        let document = ReaderDocument(snapshot: Self.snapshot([page]))
        #expect(Self.body.count >= 200)
        #expect(document.blocks.allSatisfy { $0.kind == .prose })
        let rows = document.rows(width: width)
        #expect(Self.words(rows.map(\.text).joined(separator: " ")) == Self.expectedWords(1) + Self.expectedWords(5))
        #expect(!rows.contains { $0.text.contains("…") })
        #expect(Self.fits(rows, width: width))
        #expect(Set(rows.flatMap(\.refs)) == Set(1...8))
    }

    @Test func aDataTableWithHeadersKeepsItsRowsAndWrapsThem() {
        let titles = ["Name", "Details", "Action"]
        let header = SnapshotNode(role: "row", children: titles.map { SnapshotNode(role: "ColumnHeader", name: $0) })
        let detail = "A short description that goes on for long enough to need a second line in a narrow pane"
        let row = SnapshotNode(role: "row", children: [
            SnapshotNode(role: "cell", name: "Widget"), SnapshotNode(role: "cell", name: detail),
            SnapshotNode(role: "cell", children: [SnapshotNode(role: "button", name: "Buy", ref: .element(9))])
        ])
        let document = ReaderDocument(snapshot: Self.snapshot([SnapshotNode(role: "table", children: [header, row])]))
        #expect(document.blocks.map(\.kind) == [.tableRow, .tableRow])
        #expect(document.blocks[0].text == "│ Name │ Details │ Action │")
        let rows = document.rows(width: 48)
        #expect(rows.count > 2)
        #expect(Self.fits(rows, width: 48))
        #expect(Self.words(rows.map(\.text).joined(separator: " ")).contains("Widget"))
        #expect(Self.solid(rows.dropFirst().map(\.text).joined()) == Self.solid(document.blocks[1].text))
        #expect(rows.flatMap(\.refs) == [9])
    }

    @Test func everyElementKeepsALineAfterWrapping() {
        let links = (1...6).map { Self.link("Link number \($0) with a title", $0) }
        let row = SnapshotNode(role: "row", children: links.map { SnapshotNode(role: "cell", children: [$0]) })
        let header = SnapshotNode(role: "row", children: [SnapshotNode(role: "rowheader", name: "Links")])
        let document = ReaderDocument(snapshot: Self.snapshot([SnapshotNode(role: "table", children: [header, row])]))
        #expect(document.blocks.allSatisfy { $0.kind == .tableRow })
        for width in Self.widths {
            let rows = document.rows(width: width)
            #expect(Set(rows.flatMap(\.refs)) == Set(1...6))
            #expect(Self.marksAreWhole(rows))
            #expect(Self.fits(rows, width: width))
        }
    }

    @Test func aTableIsLayoutOnlyWithoutHeadersAndWithAnIndicator() {
        func kinds(_ table: SnapshotNode) -> [ReaderBlock.Kind] {
            ReaderDocument(snapshot: Self.snapshot([table])).blocks.map(\.kind)
        }
        func row(_ cells: [String]) -> SnapshotNode {
            SnapshotNode(role: "row", children: cells.map { SnapshotNode(role: "cell", name: $0) })
        }
        let data = SnapshotNode(role: "table", children: [row(["a", "b"]), row(["c", "d"])])
        #expect(kinds(data) == [.tableRow, .tableRow])
        let single = SnapshotNode(role: "table", children: [row(["a", ""]), row(["c"])])
        #expect(kinds(single) == [.prose, .prose])
        let wide = SnapshotNode(role: "table", children: [row([String(repeating: "word ", count: 13), "b"])])
        #expect(kinds(wide) == [.prose, .prose])
        let sixty = SnapshotNode(role: "table", children: [row([String(repeating: "x", count: 60), "b"])])
        #expect(kinds(sixty) == [.tableRow])
        let headed = SnapshotNode(role: "table", children: [
            SnapshotNode(role: "row", children: [SnapshotNode(role: "columnheader", name: "Only")]), row(["a"])
        ])
        #expect(kinds(headed) == [.tableRow, .tableRow])
        let holder = SnapshotNode(role: "row", children: [SnapshotNode(role: "cell", children: [data])])
        let nested = SnapshotNode(role: "table", children: [holder, row(["x", "y"])])
        #expect(kinds(nested) == [.tableRow, .tableRow, .prose, .prose])
    }

    // MARK: - Display-width wrapping (#2)

    @Test(arguments: widths)
    func koreanProseWrapsByDisplayWidth(_ width: Int) {
        let sentence = "웹 브라우저는 인터넷에 있는 문서를 읽고 보여 주는 프로그램이며 [e1] 사용자는 주소를 입력해 이동한다."
        let text = Array(repeating: sentence, count: 4).joined(separator: " ")
        let rows = Self.proseRows(text, refs: [1], width: width)
        #expect(rows.count > 1 || width == 132)
        #expect(Self.fits(rows, width: width))
        #expect(Self.solid(rows.map(\.text).joined()) == Self.solid(text))
        #expect(Self.marksAreWhole(rows))
        #expect(rows.allSatisfy { !$0.text.hasPrefix(" ") && !$0.text.hasSuffix(" ") })
    }

    @Test(arguments: widths)
    func aSpacelessChineseRunBreaksAtColumnBoundaries(_ width: Int) {
        let text = String(repeating: "中文测试一二三四五六七八九十", count: 10)
        #expect(text.count >= 60)
        let rows = Self.proseRows(text, width: width)
        let measure = ReaderDocument.measure(for: width)
        #expect(rows.count == (text.count * 2 + measure - 1) / measure)
        #expect(Self.fits(rows, width: width))
        #expect(rows.map(\.text).joined() == text)
    }

    @Test(arguments: widths)
    func japaneseAndTwoColumnEmojiStayInsideTheMeasure(_ width: Int) {
        let kana = String(repeating: "これは日本語の文章です。😀🎉👨‍👩‍👧 ", count: 6)
        let emoji = String(repeating: "😀", count: 50) + " " + String(repeating: "🇯🇵", count: 30)
        for text in [kana, emoji, kana + emoji] {
            let rows = Self.proseRows(text, width: width)
            #expect(Self.fits(rows, width: width))
            #expect(Self.solid(rows.map(\.text).joined()) == Self.solid(text))
        }
    }

    @Test(arguments: widths)
    func elementMarksInMixedTextAreNeverSplit(_ width: Int) {
        let numbers = (1...24).map { $0 * 11 }
        let spaced = numbers.map { "한국어[e\($0)]다음English漢字" }.joined(separator: " ")
        let packed = numbers.map { "漢字[e\($0)]仮名" }.joined()
        let wide = "영어 [e270] " + String(repeating: "中", count: 30) + "[e1]" + String(repeating: "文", count: 30)
        for (text, refs) in [(spaced, numbers), (packed, numbers), (wide, [270, 1])] {
            let rows = Self.proseRows(text, refs: refs, width: width)
            #expect(Self.fits(rows, width: width))
            #expect(Self.marksAreWhole(rows))
            #expect(Self.solid(rows.map(\.text).joined()) == Self.solid(text))
            #expect(Set(rows.flatMap(\.refs)) == Set(refs))
        }
    }

    @Test func prefixedBlocksStayInsideTheMeasureOnEveryLine() {
        let text = "긴 설명 텍스트가 여러 줄에 걸쳐 이어지며 [e3] 접두사 폭까지 계산해야 한다. " + String(repeating: "中", count: 40)
        let kinds: [ReaderBlock.Kind] = [
            .heading(level: 3), .listItem(depth: 2), .alert, .control, .image
        ]
        for width in Self.widths {
            let blocks = kinds.enumerated().map { index, kind in
                ReaderBlock(id: "b\(index)", kind: kind, text: text, refs: [3])
            }
            let rows = ReaderDocument(blocks: blocks).rows(width: width)
            #expect(Self.fits(rows, width: width))
        }
    }

    // MARK: - Inline spacing (#10)

    static let spacingCases: [SpacingCase] = [
        SpacingCase(nodes: [text("2024년 기준"), text(",")], expected: "2024년 기준,"),
        SpacingCase(
            nodes: [text("웹 브라우저"), text("("), link("영어", 57), text(":"), text("web browser"), text(")")],
            expected: "웹 브라우저 (영어 [e57]: web browser)"),
        SpacingCase(nodes: [text("...이다"), text(".")], expected: "...이다."),
        SpacingCase(nodes: [link("Click", 1), text("here")], expected: "Click [e1] here"),
        SpacingCase(nodes: [text("(note)"), text("and more")], expected: "(note) and more"),
        SpacingCase(nodes: [text("50"), text("%"), text("of users")], expected: "50% of users"),
        SpacingCase(nodes: [text("“quoted”"), text("。"), text("다음 문장")], expected: "“quoted”。 다음 문장"),
        SpacingCase(nodes: [text("가"), text("「"), text("나"), text("」"), text("다")], expected: "가 「나」 다")
    ]

    @Test(arguments: spacingCases)
    func fragmentsJoinWithOneSpaceExceptAroundPunctuation(_ spacing: SpacingCase) {
        // A heading joins its children in `inlineText`; a paragraph joins its runs when it flushes.
        let heading = SnapshotNode(role: "heading", level: 2, children: spacing.nodes)
        let paragraph = SnapshotNode(role: "paragraph", children: spacing.nodes)
        let document = ReaderDocument(snapshot: Self.snapshot([heading, paragraph]))
        #expect(document.blocks.map(\.text) == [spacing.expected, spacing.expected])
    }

    @Test func nestedLinksKeepPunctuationAttached() {
        let inner = SnapshotNode(role: "link", children: [
            Self.text("("), Self.link("영어", 57), Self.text(":"), Self.text("web browser"), Self.text(")")
        ])
        let lead = Self.text("웹 브라우저")
        let heading = SnapshotNode(role: "heading", level: 1, children: [lead, inner, Self.text(".")])
        let document = ReaderDocument(snapshot: Self.snapshot([heading]))
        #expect(document.blocks.map(\.text) == ["웹 브라우저 (영어 [e57]: web browser)."])
        #expect(document.blocks[0].refs == [57])
    }
}
