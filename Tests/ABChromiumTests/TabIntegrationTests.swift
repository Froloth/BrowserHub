import ABChromium
import ABCore
import ABFixtureServer
import Foundation
import Testing

@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct TabIntegrationTests {
    @Test func popupDiscoveryIsolatesEventsRefsAndScreenshotsAndHandlesClose() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        let tempArtifacts = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-tab-shots-\(UUID().uuidString.prefix(8))").path
        defer { try? FileManager.default.removeItem(atPath: tempArtifacts) }

        try await TestBrowser.with { browser in
            let page1 = try await browser.activePage()
            let opened1 = try await page1.open(try PageURL(parsing: server.url("/tabs.html")))
            let snap1 = try await page1.snapshot(mode: .interactive)
            let noteRef = try #require(findNode(role: "textbox", name: "Home note", in: snap1.nodes)?.ref)
            let popupTabID = try await openPopup(browser, from: snap1, server: server)

            // Separate RefTable generation & event isolation on t2 while t1 remains intact.
            let page2 = try await browser.tabs.page(for: popupTabID)
            try await verifyTabIsolation(
                page1: page1, page2: page2, noteRef: noteRef, openedGeneration: opened1.generation, server: server)

            let snap2After = try await reopenPopupAndClick(page2, server: server)
            try await verifyPerTabScreenshots(page1: page1, page2: page2, directory: tempArtifacts)
            try await verifySelfCloseAndLastTab(browser, popupTabID: popupTabID, popupSnapshot: snap2After)
        }
    }

    /// Clicks the popup link on t1: t2 opens in the background with t1 as its opener.
    private func openPopup(
        _ browser: ChromiumBrowser,
        from snapshot: Snapshot,
        server: FixtureServer
    ) async throws -> TabID {
        let popupLinkRef = try #require(findNode(role: "link", name: "Open popup", in: snapshot.nodes)?.ref)
        let clickOutcome = try await browser.tabs.performAction(
            on: nil, timeout: .seconds(10)
        ) { page async throws(ABError) in
            try await page.click(target: .elementRef(refNumber(popupLinkRef)))
        }
        let popupTabID = try TabID(number: 2)
        #expect(clickOutcome.openedTab == popupTabID)

        let tabsAfterPopup = try await browser.tabs.list()
        #expect(tabsAfterPopup.count == 2)
        #expect(tabsAfterPopup[0].id == .first)
        #expect(tabsAfterPopup[0].active)
        #expect(tabsAfterPopup[0].opener == nil)
        #expect(tabsAfterPopup[1].id == popupTabID)
        #expect(!tabsAfterPopup[1].active)
        #expect(tabsAfterPopup[1].opener == .first)
        #expect(tabsAfterPopup[1].url == server.url("/popup.html"))
        return popupTabID
    }

    private func verifyTabIsolation(
        page1: BrowserPage,
        page2: BrowserPage,
        noteRef: Ref,
        openedGeneration: Int,
        server: FixtureServer
    ) async throws {
        let snap2 = try await page2.snapshot(mode: .interactive)
        #expect(snap2.tab == "t2")
        #expect(snap2.generation == 1)
        #expect(findNode(role: "button", name: "Popup action", in: snap2.nodes) != nil)

        // Navigating t2 does not invalidate t1's RefTable or mainSessionID event stream.
        _ = try await page2.open(try PageURL(parsing: server.url("/inner.html")))
        let t1AfterNav = try await page1.snapshot(mode: .interactive)
        #expect(t1AfterNav.generation == openedGeneration)
        _ = try await page1.fill(target: .elementRef(refNumber(noteRef)), value: "t1-still-valid")
        let t1Note = try await page1.get(property: .value, target: .elementRef(refNumber(noteRef)))
        #expect(t1Note.value == "t1-still-valid")
    }

    /// Returns t2 to /popup.html, re-snapshots for fresh popup refs and clicks the popup button.
    private func reopenPopupAndClick(_ page2: BrowserPage, server: FixtureServer) async throws -> Snapshot {
        _ = try await page2.open(try PageURL(parsing: server.url("/popup.html")))
        let snap2After = try await page2.snapshot(mode: .interactive)
        let popupBtnRef = try #require(findNode(role: "button", name: "Popup action", in: snap2After.nodes)?.ref)
        _ = try await page2.click(target: .elementRef(refNumber(popupBtnRef)))
        return snap2After
    }

    /// Per-tab default screenshot names prevent overwrites.
    private func verifyPerTabScreenshots(page1: BrowserPage, page2: BrowserPage, directory: String) async throws {
        let shot1 = try await page1.screenshot(
            outputPath: nil, fullPage: false, inline: false, defaultDirectory: directory)
        let shot2 = try await page2.screenshot(
            outputPath: nil, fullPage: false, inline: false, defaultDirectory: directory)
        #expect(try #require(shot1.path).contains("screenshot-t1-"))
        #expect(try #require(shot2.path).contains("screenshot-t2-"))
    }

    /// Switching to t2 and letting window.close() run removes t2 and promotes opener t1.
    private func verifySelfCloseAndLastTab(
        _ browser: ChromiumBrowser,
        popupTabID: TabID,
        popupSnapshot: Snapshot
    ) async throws {
        let switched = try await browser.tabs.switchTab(popupTabID)
        #expect(switched.active)
        let selfCloseRef = try #require(
            findNode(role: "button", name: "Close popup", in: popupSnapshot.nodes)?.ref)
        _ = try await browser.tabs.performAction(
            on: popupTabID, timeout: .seconds(10)
        ) { page async throws(ABError) in
            try await page.click(target: .elementRef(refNumber(selfCloseRef)))
        }

        let deadline = ContinuousClock.now + .seconds(3)
        var remaining = try await browser.tabs.list()
        while remaining.count > 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            remaining = try await browser.tabs.list()
        }
        #expect(remaining.map(\.id) == [.first])
        #expect(remaining.first?.active == true)

        // Closing the sole remaining tab is rejected.
        do {
            _ = try await browser.tabs.closeTab(.first)
            Issue.record("closing the last tab succeeded unexpectedly")
        } catch {
            #expect(error.code == .actionFailed)
        }
    }

    private func refNumber(_ ref: Ref) -> Int {
        switch ref {
        case .element(let number), .frame(let number): number
        }
    }

    private func findNode(role: String, name: String, in nodes: [SnapshotNode]) -> SnapshotNode? {
        for node in nodes {
            if node.role == role, node.name == name { return node }
            if let match = findNode(role: role, name: name, in: node.children) { return match }
        }
        return nil
    }
}
