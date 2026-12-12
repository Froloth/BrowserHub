import ABCore
import Testing

/// Where `--diff` baselines are stored, and how a token cut moves them.
@Suite struct SnapshotDiffBaselineTests {
    /// One tab as `BrowserPage` keeps it: a ref table and the baselines keyed by mode and filter.
    struct Tab {
        var refs = RefTable()
        var baselines: [DiffBaselineKey: Snapshot] = [:]

        mutating func snapshot(_ raw: RawSnapshot, _ options: SnapshotOptions, diff: Bool = false) throws -> Snapshot {
            let previous: Snapshot?? = diff ? .some(baselines[DiffBaselineKey(diffOptions: options)]) : nil
            let result = try BudgetFixture.assemble(raw, options, refs: &refs, diff: previous)
            #expect((result.baseline == nil) == (result.baselineKey == nil))
            if let baseline = result.baseline, let key = result.baselineKey {
                baselines[key] = baseline
            }
            return result.snapshot
        }
    }

    private static let full = SnapshotOptions(mode: .full)

    private static func budget(_ tokens: Int) -> SnapshotOptions {
        SnapshotOptions(mode: .full, maxTokens: tokens)
    }

    /// `bigPage` with every button renamed (a changed ref node) and every heading renamed (a removed and an
    /// added content node without a ref).
    private static func changedPage(sections: Int) -> RawSnapshot {
        var raw = BudgetFixture.bigPage(sections: sections)
        for index in raw.main.nodes.indices {
            switch raw.main.nodes[index].role {
            case "button": raw.main.nodes[index].name += " now"
            case "heading": raw.main.nodes[index].name += " new"
            default: break
            }
        }
        return raw
    }

    private static func names(_ nodes: [SnapshotNode]) -> [String] {
        nodes.flatMap { node in [node.name] + names(node.children) }
    }

    @Test(arguments: [40, 80, 120])
    func aCutDiffLeavesTheRestForTheNextDiff(tokens: Int) throws {
        let before = BudgetFixture.bigPage(sections: 4)
        let after = Self.changedPage(sections: 4)

        // The same history without a budget gives the complete diff.
        var reference = Tab()
        _ = try reference.snapshot(before, Self.full)
        let complete = try #require(try reference.snapshot(after, Self.full, diff: true).diff)

        var tab = Tab()
        _ = try tab.snapshot(before, Self.full)
        let cut = try tab.snapshot(after, Self.budget(tokens), diff: true)
        #expect(SnapshotRenderer.text(cut).utf8.count <= tokens * 4)
        let cutDiff = try #require(cut.diff)
        #expect(cutDiff.changed)
        #expect(cutDiff.addedOrChanged.count < complete.addedOrChanged.count)

        let rest = try tab.snapshot(after, Self.full, diff: true)
        let restDiff = try #require(rest.diff)
        #expect(restDiff.changed)
        // Every new or changed node arrives exactly once across the two diffs.
        let added = Self.names(cutDiff.addedOrChanged) + Self.names(restDiff.addedOrChanged)
        #expect(added.sorted() == Self.names(complete.addedOrChanged).sorted())
        #expect(added.contains("Act 4 now"))
        #expect(added.contains("Heading 4 new"))
        // Removed content is reported until it has been delivered once.
        let removed = Self.names(cutDiff.removed) + Self.names(restDiff.removed)
        #expect(Set(removed).isSubset(of: Self.names(complete.removed)))
        #expect(removed.filter { $0.hasPrefix("Heading") }.sorted() == (1...4).map { "Heading \($0)" })

        let settled = try tab.snapshot(after, Self.full, diff: true)
        #expect(settled.diff == SnapshotDiff(changed: false, addedOrChanged: [], removed: []))
    }

    @Test func aCutFirstDiffLeavesTheRestForTheNextDiff() throws {
        let page = BudgetFixture.bigPage(sections: 4)
        var reference = Tab()
        let complete = try reference.snapshot(page, Self.full, diff: true)

        var tab = Tab()
        let cut = try tab.snapshot(page, Self.budget(60), diff: true)
        #expect(SnapshotRenderer.text(cut).utf8.count <= 60 * 4)
        #expect(cut.diff?.changed == true)
        let rest = try tab.snapshot(page, Self.full, diff: true)
        #expect(rest.diff?.changed == true)
        // A first diff delivers the tree; the next one delivers only the entries a diff compares, so the
        // landmarks and unnamed containers the cut left out are not repeated. Every entry arrives once.
        let isEntry = { (name: String) in !name.isEmpty && !name.hasPrefix("Section") }
        let delivered = (Self.names(cut.nodes) + Self.names(rest.nodes)).filter(isEntry)
        #expect(delivered.sorted() == Self.names(complete.nodes).filter(isEntry).sorted())
        #expect(BudgetFixture.refs(in: cut.nodes) + BudgetFixture.refs(in: rest.nodes)
            == BudgetFixture.refs(in: complete.nodes))

        let settled = try tab.snapshot(page, Self.full, diff: true)
        #expect(settled.diff?.changed == false)
    }

    @Test func filteredDiffsKeepTheirOwnBaselines() throws {
        var main = Raw.frame(
            "main",
            [
                Node("region", "Tall", [:], [Node("button", "Visible"), Node("button", "Below")]),
                Node("button", "Gone")
            ])
        for index in main.nodes.indices where main.nodes[index].role != AXRole.document {
            main.nodes[index].inViewport = !["Tall", "Below", "Gone"].contains(main.nodes[index].name)
        }
        let raw = RawSnapshot(main: main)
        let viewport = SnapshotOptions(mode: .full, viewportOnly: true)
        let shallow = SnapshotOptions(mode: .full, maxDepth: 1)

        var tab = Tab()
        _ = try tab.snapshot(raw, Self.full)
        let onScreen = try tab.snapshot(raw, viewport, diff: true)
        #expect(onScreen.diff?.changed == true)
        #expect(Self.names(onScreen.nodes).contains("Visible"))
        #expect(!Self.names(onScreen.nodes).contains("Gone"))
        // The viewport diff did not replace the whole-page baseline, so nothing it left out counts as new.
        let whole = try tab.snapshot(raw, Self.full, diff: true)
        #expect(whole.diff == SnapshotDiff(changed: false, addedOrChanged: [], removed: []))
        #expect(try tab.snapshot(raw, viewport, diff: true).diff?.changed == false)

        // A depth-limited diff starts from its own empty baseline and leaves the others alone.
        #expect(try tab.snapshot(raw, shallow, diff: true).diff?.changed == true)
        #expect(try tab.snapshot(raw, shallow, diff: true).diff?.changed == false)
        #expect(try tab.snapshot(raw, Self.full, diff: true).diff?.changed == false)
        #expect(try tab.snapshot(raw, viewport, diff: true).diff?.changed == false)
        #expect(Set(tab.baselines.keys) == [
            DiffBaselineKey(mode: .full),
            DiffBaselineKey(mode: .full, viewportOnly: true),
            DiffBaselineKey(mode: .full, maxDepth: 1)
        ])

        // Filtered or cut snapshots without --diff never touch a baseline.
        let stored = tab.baselines
        _ = try tab.snapshot(raw, viewport)
        _ = try tab.snapshot(raw, shallow)
        _ = try tab.snapshot(raw, Self.budget(10))
        #expect(tab.baselines == stored)
    }
}
