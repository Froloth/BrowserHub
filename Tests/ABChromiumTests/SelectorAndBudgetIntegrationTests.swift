import ABChromium
import ABCore
import ABFixtureServer
import Foundation
import Testing

/// `text=` / `role=` targets and snapshot budgets against a real browser.
@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct SelectorAndBudgetIntegrationTests {
    private func withLab<T: Sendable>(_ body: (BrowserPage, FixtureServer) async throws -> T) async throws -> T {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }
        return try await TestBrowser.with { browser in
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url("/selectors-and-budgets.html")))
            return try await body(page, server)
        }
    }

    private func target(_ text: String) throws -> ActionTarget {
        try ActionTarget(parsing: text)
    }

    @Test func textAndRoleTargetsWorkInDocumentShadowRootAndFrames() async throws {
        try await withLab { page, _ in
            #expect(try await page.get(property: .count, target: target("role=button")).value == 10)
            #expect(try await page.get(property: .count, target: target("text=save")).value == 2)
            #expect(try await page.get(property: .count, target: target(#"text="Save all""#)).value == 1)
            let heading = try await page.get(property: .text, target: target("role=heading[level=1]"))
            #expect(heading.value == "Selector lab")
            #expect(try await page.get(property: .text, target: target("text=welcome")).value
                == "Welcome to the selector lab")

            _ = try await page.fill(target: target(#"role=textbox[name="Full name"]"#), value: "Ada")
            _ = try await page.click(target: target(#"text="Save profile""#))
            #expect(try await page.get(property: .text, target: .css("#status")).value == "Saved Ada")
            #expect(try await page.get(property: .count, target: target("text=save")).value == 3)

            _ = try await page.click(target: target("role=button[name=shadow]"))
            let shadow = try await page.get(property: .text, target: target("text=Shadow clicked"))
            #expect(shadow.value == "Shadow clicked")

            _ = try await page.fill(target: target("role=textbox[name='Same field']"), value: "inside")
            #expect(try await page.get(property: .value, target: target("role=textbox[name='Same field']")).value
                == "inside")
            _ = try await page.click(target: target(#"role=button[name="Cross frame action"]"#))
            let waited = try await page.wait(spec: WaitSpec(target: target("text=Cross clicked")), timeout: .seconds(5))
            #expect(waited.matched)

            let missing = await #expect(throws: ABError.self) {
                try await page.click(target: try target("text=No such text"), timeout: .milliseconds(300))
            }
            #expect(missing?.code == .targetNotFound)
        }
    }

    @Test func viewportKeepsOnlyWhatIsOnScreen() async throws {
        try await withLab { page, _ in
            let everything = SnapshotRenderer.text(try await page.snapshot(request: SnapshotRequest(mode: .full)))
            #expect(everything.contains("Clip hidden"))
            #expect(everything.contains("Far away button"))
            // Chrome 159 leaves `visibility: hidden` content out of the tree, with or without --viewport.
            #expect(!everything.contains("Ghost paragraph"))

            // A filtered diff has its own baseline and leaves the whole-page baseline alone.
            let viewportDiff = try await page.snapshot(
                request: SnapshotRequest(mode: .full, viewportOnly: true, diff: true))
            #expect(viewportDiff.diff?.changed == true)
            #expect(!SnapshotRenderer.text(viewportDiff).contains("Far away button"))
            let wholeDiff = try await page.snapshot(request: SnapshotRequest(mode: .full, diff: true))
            #expect(wholeDiff.diff == SnapshotDiff(changed: false, addedOrChanged: [], removed: []))
            let viewportAgain = try await page.snapshot(
                request: SnapshotRequest(mode: .full, viewportOnly: true, diff: true))
            #expect(viewportAgain.diff?.changed == false)

            let top = SnapshotRenderer.text(
                try await page.snapshot(request: SnapshotRequest(mode: .full, viewportOnly: true)))
            #expect(top.contains(#"- heading "Selector lab""#))
            #expect(top.contains(#"- button "Clip top""#))
            #expect(!top.contains("Clip hidden"))
            #expect(top.contains(#"- button "Same frame action""#))
            #expect(top.contains(#"- button "Cross frame action""#))
            #expect(!top.contains("Far away button"))

            _ = try await page.eval(expression: "document.getElementById('far').scrollIntoView(); true")
            let far = SnapshotRenderer.text(
                try await page.snapshot(request: SnapshotRequest(mode: .interactive, viewportOnly: true)))
            #expect(far.contains(#"- button "Far away button""#))
            #expect(!far.contains(#"heading "Selector lab""#))
            #expect(!far.contains("frame action"))
        }
    }

    @Test func budgetsCutWithHintsAndRegisterOnlyDeliveredRefs() async throws {
        try await withLab { page, _ in
            let shallow = try await page.snapshot(request: SnapshotRequest(mode: .interactive, maxDepth: 1))
            let shallowText = SnapshotRenderer.text(shallow)
            #expect(shallowText.contains("more (use --scope @f1)"))
            let delivered = refs(in: shallow.nodes)
            let highest = delivered.compactMap(elementNumber).max() ?? 0
            let cutRef = await #expect(throws: ABError.self) {
                try await page.click(target: .elementRef(highest + 1), timeout: .milliseconds(300))
            }
            #expect(cutRef?.code == .staleRef)

            let scoped = try await page.snapshot(request: SnapshotRequest(mode: .interactive, scope: .frame(1)))
            let scopedText = SnapshotRenderer.text(scoped)
            #expect(scopedText.contains(#"- button "Same frame action" @e"#))
            #expect(!scopedText.contains(#"heading "Selector lab""#))
            #expect(!scopedText.contains("Cross frame action"))

            let budget = 60
            let small = try await page.snapshot(request: SnapshotRequest(mode: .full, maxTokens: budget))
            let smallText = SnapshotRenderer.text(small)
            #expect(smallText.utf8.count <= budget * 4)
            #expect(smallText.contains("more ("))
            #expect(small.omittedNodes != nil || smallText.contains("(use --scope"))

            let stale = await #expect(throws: ABError.self) {
                try await page.snapshot(request: SnapshotRequest(scope: .element(9_999)))
            }
            #expect(stale?.code == .staleRef)
        }
    }

    @Test func textModeAndDiffs() async throws {
        try await withLab { page, _ in
            let text = try await page.snapshot(request: SnapshotRequest(mode: .text))
            let markdown = try #require(text.markdown)
            #expect(markdown.contains("# Selector lab\n"))
            #expect(markdown.contains("Secret code: [password, filled]"))
            #expect(markdown.contains("- Apple\n"))
            #expect(!SnapshotRenderer.text(text).contains("s3cr3t-value"))
            #expect(text.nodes.isEmpty)
            let noRefs = await #expect(throws: ABError.self) {
                try await page.click(target: .elementRef(1), timeout: .milliseconds(300))
            }
            #expect(noRefs?.code == .staleRef)

            let first = try await page.snapshot(request: SnapshotRequest(mode: .full, diff: true))
            #expect(first.diff?.changed == true)
            let second = try await page.snapshot(request: SnapshotRequest(mode: .full, diff: true))
            #expect(second.diff?.changed == false)
            #expect(SnapshotRenderer.text(second).contains("diff=unchanged"))

            _ = try await page.click(target: .css("#add"))
            _ = try await page.click(target: .css("#remove"))
            let fullDiff = SnapshotRequest(mode: .full, diff: true)
            let third = SnapshotRenderer.text(try await page.snapshot(request: fullDiff))
            #expect(third.contains("diff=changed"))
            #expect(third.contains("\n+ text \"Durian\"\n"))
            #expect(third.contains("\n- text \"Apple\"\n"))

            let invalid = await #expect(throws: ABError.self) {
                try await page.snapshot(request: SnapshotRequest(mode: .text, diff: true))
            }
            #expect(invalid?.code == .invalidArguments)
        }
    }

    private func refs(in nodes: [SnapshotNode]) -> [Ref] {
        nodes.flatMap { node in (node.ref.map { [$0] } ?? []) + refs(in: node.children) }
    }

    private func elementNumber(_ ref: Ref) -> Int? {
        if case .element(let number) = ref { return number }
        return nil
    }
}
