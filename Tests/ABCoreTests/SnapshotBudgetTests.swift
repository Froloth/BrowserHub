import ABCore
import Foundation
import Testing

/// Depth and token budgets, scope and viewport filtering, Markdown, diffs and the ref commit rule.
/// Builders shared by the budget, Markdown and diff suites.
enum BudgetFixture {
    static let header = Snapshot(tab: "t1", url: "https://example.test/", title: "T", generation: 1, nodes: [])

    /// A page with `sections` landmarks, each with a heading, a paragraph, a list of links and a button.
    static func bigPage(sections: Int) -> RawSnapshot {
        let content = (1...sections).map { section in
            Node(
                "region", "Section \(section)", [:],
                [
                    Node("heading", "Heading \(section)", ["level": "2"]),
                    Node("paragraph", "", [:], [.text("Body text of section \(section), long enough to cost bytes.")]),
                    Node("list", "", [:], (1...3).map { item in
                        Node("listitem", "", [:], [Node("link", "Link \(section).\(item)", ["focusable": "true"])])
                    }),
                    Node("button", "Act \(section)", ["focusable": "true"])
                ])
        }
        return RawSnapshot(main: Raw.frame("main", content))
    }

    static func assemble(
        _ raw: RawSnapshot,
        _ options: SnapshotOptions,
        refs: inout RefTable,
        diff previous: Snapshot?? = nil
    ) throws -> AssembledSnapshot {
        try #require(SnapshotAssembler.assemble(raw, header: header, options: options, diff: previous, refs: &refs))
    }

    static func emitted(_ nodes: [SnapshotNode]) -> (count: Int, omitted: Int) {
        nodes.reduce(into: (count: 0, omitted: 0)) { total, node in
            let below = emitted(node.children)
            total.count += 1 + below.count
            total.omitted += (node.omittedChildren ?? 0) + below.omitted
        }
    }

    static func refs(in nodes: [SnapshotNode]) -> [Ref] {
        nodes.flatMap { node in (node.ref.map { [$0] } ?? []) + refs(in: node.children) }
    }

    /// The snapshot as a decoder sees it: node keys and the interactive flag are not part of the wire form.
    static func withoutKeys(_ snapshot: Snapshot) -> Snapshot {
        func strip(_ nodes: [SnapshotNode]) -> [SnapshotNode] {
            nodes.map { node in
                var node = node
                node.key = nil
                node.isInteractive = node.ref != nil
                node.children = strip(node.children)
                return node
            }
        }
        var result = snapshot
        result.nodes = strip(snapshot.nodes)
        return result
    }
}

@Suite struct SnapshotBudgetTests {
    // MARK: - Depth

    @Test func depthLimitCountsWhatItCutsAndHintsAtTheScope() throws {
        var table = RefTable()
        let result = try BudgetFixture.assemble(LoginPage.raw, SnapshotOptions(mode: .full, maxDepth: 1), refs: &table)
        let lines = SnapshotRenderer.text(result.snapshot).split(separator: "\n").dropFirst().joined(separator: "\n")
        #expect(lines == """
            - heading "Sign in" [level=1]
            - textbox "Email" @e1
            - textbox "Password" @e2 [password]
            - checkbox "Remember me" @e3 [checked]
            - button "Continue" @e4
            - paragraph:
              … 2 more (increase --depth)
            - iframe "Payment" @f1:
              … 1 more (use --scope @f1)
            """)
        // The textbox inside the frame was cut, so it has no ref yet.
        #expect(table.count == 5)
        let full = SnapshotNormalizer.normalize(LoginPage.raw, options: SnapshotOptions(mode: .full))
        let cut = BudgetFixture.emitted(result.snapshot.nodes)
        #expect(cut.count + cut.omitted == SnapshotBudgeter.countSubtree(full))
    }

    // MARK: - Token budget

    @Test func tokenBudgetsAreKeptAndEveryCutNodeIsCounted() throws {
        let raw = BudgetFixture.bigPage(sections: 12)
        for mode in [SnapshotMode.full, .interactive] {
            var plainTable = RefTable()
            let plain = try BudgetFixture.assemble(raw, SnapshotOptions(mode: mode), refs: &plainTable).snapshot
            let total = SnapshotBudgeter.countSubtree(plain.nodes)
            let floor = SnapshotRenderer.header(plain).utf8.count + 80
            for maxTokens in stride(from: 1, through: SnapshotRenderer.text(plain).utf8.count / 4 + 2, by: 7) {
                var table = RefTable()
                let options = SnapshotOptions(mode: mode, maxTokens: maxTokens)
                let cut = try BudgetFixture.assemble(raw, options, refs: &table)
                let text = SnapshotRenderer.text(cut.snapshot)
                if maxTokens * 4 >= floor {
                    #expect(text.utf8.count <= maxTokens * 4, "mode \(mode) budget \(maxTokens)")
                }
                let kept = BudgetFixture.emitted(cut.snapshot.nodes)
                #expect(kept.count + kept.omitted + (cut.snapshot.omittedNodes ?? 0) == total)
                // Only delivered refs are registered, with the numbers the caller sees.
                let delivered = BudgetFixture.refs(in: cut.snapshot.nodes)
                #expect(table.count == delivered.count)
                for ref in delivered {
                    #expect(throws: Never.self) { try table.resolve(ref) }
                }
            }
        }
    }

    @Test func refsOfACutSnapshotStayValidForLaterSnapshots() throws {
        var table = RefTable()
        let options = SnapshotOptions(mode: .full, maxTokens: 70)
        let snapshot = try BudgetFixture.assemble(LoginPage.raw, options, refs: &table).snapshot
        #expect(SnapshotRenderer.text(snapshot).utf8.count <= 280)
        #expect(snapshot.omittedNodes != nil)
        // Whatever was cut can be reached later: a plain snapshot assigns the next refs to it.
        var follow = table
        let plain = try BudgetFixture.assemble(LoginPage.raw, SnapshotOptions(mode: .full), refs: &follow).snapshot
        #expect(BudgetFixture.refs(in: plain.nodes).count == 7)
        #expect(BudgetFixture.refs(in: snapshot.nodes).allSatisfy { BudgetFixture.refs(in: plain.nodes).contains($0) })
    }

    @Test func iframeCutHintNamesTheFrameRef() throws {
        let main = Raw.frame("main", [Node("button", "Top"), Node("iframe", "Payment", backend: 40)])
        let fields = (1...3).map { Node("textbox", "Field number \($0)", ["focusable": "true"]) }
        let raw = RawSnapshot(main: main, childFrames: [Raw.frame("pay", owner: Raw.key("main", 40), fields)])
        var table = RefTable()
        let full = try BudgetFixture.assemble(raw, SnapshotOptions(mode: .full), refs: &table).snapshot
        let text = SnapshotRenderer.text(full)
        // A budget that keeps the frame line and its omission line, but not the first field.
        let frameLineEnd = try #require(text.range(of: "@f1:\n")).upperBound
        let marker = "  … 3 more (use --scope @f1)\n"
        let budget = (text[..<frameLineEnd].utf8.count + marker.utf8.count) / 4 + 1
        var fresh = RefTable()
        let cut = try BudgetFixture.assemble(raw, SnapshotOptions(mode: .full, maxTokens: budget), refs: &fresh)
        #expect(SnapshotRenderer.text(cut.snapshot).hasSuffix("- iframe \"Payment\" @f1:\n" + marker))
        #expect(SnapshotRenderer.text(cut.snapshot).utf8.count <= budget * 4)
        #expect(fresh.count == 2)
        #expect(throws: ABError.self) { try fresh.resolve(.element(2)) }
    }

    @Test func markdownIsCutAtLineEnds() throws {
        var table = RefTable()
        let raw = BudgetFixture.bigPage(sections: 5)
        let plain = try BudgetFixture.assemble(raw, SnapshotOptions(mode: .text), refs: &table).snapshot
        let headerBytes = SnapshotRenderer.header(plain).utf8.count
        let plainBytes = SnapshotRenderer.text(plain).utf8.count
        let plainMarkdown = try #require(plain.markdown)
        for maxTokens in [1, headerBytes / 4, headerBytes / 4 + 12, headerBytes / 4 + 40, plainBytes / 4 + 1] {
            let options = SnapshotOptions(mode: .text, maxTokens: maxTokens)
            let cut = try BudgetFixture.assemble(raw, options, refs: &table).snapshot
            let text = SnapshotRenderer.text(cut)
            if plainBytes <= maxTokens * 4 {
                #expect(cut == plain)
                continue
            }
            #expect(text.hasPrefix(SnapshotRenderer.header(plain)))
            #expect(text.hasSuffix("… truncated (increase --max-tokens)\n"))
            let budgetFitsMarker = maxTokens * 4 >= headerBytes + 40
            #expect(!budgetFitsMarker || text.utf8.count <= maxTokens * 4)
            let markdown = try #require(cut.markdown)
            let wholeLines = plainMarkdown.hasPrefix(markdown)
            let partOfFirstLine = markdown.split(separator: "\n").count == 1
                && plainMarkdown.hasPrefix(markdown.dropLast())
            #expect(markdown.isEmpty || wholeLines || partOfFirstLine)
        }
        #expect(table.isEmpty)
    }

    // MARK: - Scope and viewport

    @Test func scopeKeepsOneSubtreeAndRejectsUnknownKeys() throws {
        let frameKey = Raw.key("main", LoginPage.frameOwnerBackend)
        let options = SnapshotOptions(mode: .interactive, scopeKey: frameKey)
        let scoped = try #require(SnapshotNormalizer.normalizeScoped(LoginPage.raw, options: options))
        #expect(scoped.map(\.role) == ["iframe"])
        #expect(scoped.first?.children.map(\.name) == ["Card number"])
        let missing = SnapshotOptions(mode: .full, scopeKey: Raw.key("main", 999))
        #expect(SnapshotNormalizer.normalizeScoped(LoginPage.raw, options: missing) == nil)
        #expect(SnapshotNormalizer.normalize(LoginPage.raw, options: missing).isEmpty)
    }

    @Test func viewportDropsOffscreenLeavesButKeepsContainersOfVisibleContent() {
        var main = Raw.frame(
            "main",
            [
                Node("region", "Tall", [:], [Node("button", "Visible"), Node("button", "Below")]),
                Node("paragraph", "", [:], [.text("Seen "), .text("unseen")]),
                Node("button", "Gone")
            ])
        let offscreen: Set<String> = ["Tall", "Below", "unseen", "Gone"]
        for index in main.nodes.indices where main.nodes[index].role != AXRole.document {
            main.nodes[index].inViewport = !offscreen.contains(main.nodes[index].name)
        }
        let raw = RawSnapshot(main: main)
        let options = SnapshotOptions(mode: .full, viewportOnly: true)
        var table = RefTable()
        var nodes = SnapshotNormalizer.normalize(raw, options: options)
        table.assign(to: &nodes)
        let snapshot = Snapshot(tab: "t1", url: "u", title: "", generation: 1, nodes: nodes)
        #expect(SnapshotRenderer.text(snapshot).split(separator: "\n").dropFirst().joined(separator: "\n") == """
            - region "Tall":
              - button "Visible" @e1
            - text "Seen"
            """)
        #expect(SnapshotNormalizer.normalize(raw, options: SnapshotOptions(mode: .full)).count == 3)
    }

}

/// `--mode text` Markdown, `--diff` and the wire form of budgeted snapshots.
@Suite struct SnapshotMarkdownAndDiffTests {
    // MARK: - Markdown

    @Test func markdownSummarizesControlsAndNeverShowsPasswords() throws {
        var raw = LoginPage.raw
        let passwordIndex = try #require(raw.main.nodes.firstIndex { $0.name == "Password" && $0.role == "textbox" })
        raw.main.nodes[passwordIndex].value = "hunter2"
        var table = RefTable()
        let snapshot = try BudgetFixture.assemble(raw, SnapshotOptions(mode: .text), refs: &table).snapshot
        #expect(snapshot.markdown == """
            # Sign in
            Email: [textbox]
            Password: [password, filled]
            [x] Remember me
            [button: Continue]
            Forgot your password? [Reset it]
            Card number: [textbox]

            """)
        #expect(!SnapshotRenderer.text(snapshot).contains("hunter2"))
        #expect(snapshot.nodes.isEmpty)
        #expect(table.isEmpty)
    }

    @Test func markdownWritesListsAndMessages() {
        let nodes = [
            SnapshotNode(role: "list", children: [
                SnapshotNode(role: "listitem", children: [
                    SnapshotNode(role: "text", name: "One"),
                    SnapshotNode(role: "list", children: [SnapshotNode(role: "link", name: "Deep")])
                ]),
                SnapshotNode(role: "link", name: "Two")
            ]),
            SnapshotNode(role: "alert", name: "", children: [SnapshotNode(role: "text", name: "Bad password")]),
            SnapshotNode(role: "heading", name: "Deep heading", level: 9)
        ]
        #expect(SnapshotMarkdown.render(nodes) == """
            - One
              - [Deep]
            - [Two]
            > [Alert] Bad password
            ###### Deep heading

            """)
    }

    // MARK: - Diff

    @Test func diffReportsBaselineSilenceAndChanges() throws {
        var table = RefTable()
        let options = SnapshotOptions(mode: .interactive)
        let first = try BudgetFixture.assemble(LoginPage.raw, options, refs: &table, diff: .some(nil))
        #expect(first.snapshot.diff?.changed == true)
        #expect(first.snapshot.nodes == first.snapshot.diff?.addedOrChanged)
        #expect(SnapshotRenderer.text(first.snapshot).contains("diff=changed\n+ heading \"Sign in\""))

        let second = try BudgetFixture.assemble(LoginPage.raw, options, refs: &table, diff: first.baseline)
        #expect(second.snapshot.diff == SnapshotDiff(changed: false, addedOrChanged: [], removed: []))
        #expect(SnapshotRenderer.text(second.snapshot).hasSuffix("diff=unchanged\n" + SnapshotRenderer.noChangesLine))

        var changed = LoginPage.raw
        let buttonIndex = try #require(changed.main.nodes.firstIndex { $0.name == "Continue" && $0.role == "button" })
        changed.main.nodes[buttonIndex].name = "Continue now"
        let third = try BudgetFixture.assemble(changed, options, refs: &table, diff: second.baseline)
        let lines = SnapshotRenderer.text(third.snapshot).split(separator: "\n").dropFirst()
        #expect(Array(lines) == [#"- button "Continue" @e4"#, #"+ button "Continue now" @e4"#])
        #expect(try table.resolve(.element(4)).name == "Continue now")

        let other = Snapshot(tab: "t1", url: "u", title: "", generation: 7, nodes: [])
        #expect(SnapshotDiffer.diff(previous: other, current: third.snapshot).diff?.addedOrChanged.count == 1)
    }

    @Test func diffAndScopeOptionsAreValidated() {
        struct Options {
            var mode: SnapshotMode
            var hasScope = false
            var depth: Int?
            var tokens: Int?
            var diff = false
        }
        let invalid = [
            Options(mode: .text, diff: true), Options(mode: .full, hasScope: true, diff: true),
            Options(mode: .full, depth: 0), Options(mode: .interactive, tokens: 0)
        ]
        for options in invalid {
            let error = #expect(throws: ABError.self) {
                try SnapshotAssembler.validate(
                    mode: options.mode, hasScope: options.hasScope, maxDepth: options.depth,
                    maxTokens: options.tokens, diff: options.diff)
            }
            #expect(error?.code == .invalidArguments)
        }
        #expect(throws: Never.self) {
            try SnapshotAssembler.validate(mode: .text, hasScope: true, maxDepth: 1, maxTokens: 1, diff: false)
        }
    }

    // MARK: - Wire form

    @Test func plainSnapshotsKeepTheirWireForm() throws {
        var table = RefTable()
        let snapshot = try BudgetFixture.assemble(LoginPage.raw, SnapshotOptions(mode: .full), refs: &table).snapshot
        guard case .object(let object) = try JSONValue(encoding: snapshot),
            case .object(let rendered) = SnapshotRenderer.json(snapshot)
        else {
            Issue.record("a snapshot must encode as an object")
            return
        }
        #expect(Set(object.keys) == ["generation", "tab", "url", "title", "nodes"])
        #expect(Set(rendered.keys) == Set(object.keys))
        let encoded = try JSONCoding.encode(snapshot)
        #expect(String(bytes: encoded, encoding: .utf8)?.contains("omitted") == false)
        #expect(try JSONCoding.decode(Snapshot.self, from: encoded).nodes.count == snapshot.nodes.count)

        var budgeted = table
        let depthOne = SnapshotOptions(mode: .full, maxDepth: 1)
        let cut = try BudgetFixture.assemble(LoginPage.raw, depthOne, refs: &budgeted).snapshot
        let cutJSON = String(bytes: try JSONCoding.encode(cut), encoding: .utf8) ?? ""
        #expect(cutJSON.contains(#""omittedChildren":1,"omittedHint":"use --scope @f1""#))
        let decoded = try JSONCoding.decode(Snapshot.self, from: try JSONCoding.encode(cut))
        #expect(decoded == BudgetFixture.withoutKeys(cut))
    }
}
