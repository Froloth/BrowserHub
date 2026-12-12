import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

@Suite(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"), .serialized)
struct TabEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private func withServer<T>(_ body: (FixtureServer) async throws -> T) async throws -> T {
        let server = try await FixtureServer.start(group: Self.group)
        do {
            let result = try await body(server)
            await server.stop()
            return result
        } catch {
            await server.stop()
            throw error
        }
    }

    @Test func multiTabPopupAndCliValidationLifecycle() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }

            try verifyTabValidationStartsNoDaemon(cli)
            let openGeneration = try verifyPopupOpensBesideActiveTab(cli, server: server)
            try verifyActingOnBackgroundTab(cli, server: server)
            try verifyTabListAndFailedNewTab(cli)
            try verifyClosingNewTabRestoresPreviousTab(cli, server: server, openGeneration: openGeneration)
            try verifySwitchCloseAndErrors(cli, server: server)
        }
    }

    /// Client-side validation rejects bad tab arguments before starting a daemon.
    private func verifyTabValidationStartsNoDaemon(_ cli: CLI) throws {
        for args in [
            ["snapshot", "--tab", "bad", "--json"],
            ["tab", "switch", "t0", "--json"],
            ["tab", "close", "nope", "--json"]
        ] {
            let res = try cli.run(args)
            #expect(res.status == ExitCode.usage.rawValue)
            #expect(try res.envelope().error?.code == .invalidArguments)
        }
        let noSessionList = try cli.run("tab", "list", "--json")
        #expect(noSessionList.status == ExitCode.session.rawValue)
        #expect(try noSessionList.envelope().error?.code == .sessionNotFound)
        #expect(try cli.run("daemon", "status", "--json").envelope().data == ["running": false])
    }

    /// Opens t1 and clicks the popup link: t2 opens while t1 stays active. Returns t1's generation.
    private func verifyPopupOpensBesideActiveTab(_ cli: CLI, server: FixtureServer) throws -> Int {
        let opened = try cli.run("open", server.url("/tabs.html"), "--json")
        #expect(opened.status == 0, "stderr: \(opened.stderr)")
        let openNav = try #require(try opened.envelope().data).decode(PageNavigationResult.self)
        #expect(openNav.tab == "t1")
        #expect(openNav.generation == 2)

        let snap1 = try cli.run("snapshot")
        #expect(snap1.status == 0)
        #expect(snap1.stdout.contains(#"- textbox "Home note" @e1"#))
        #expect(snap1.stdout.contains(#"- link "Open popup" @e2"#))

        let clickedPopup = try cli.run("click", "@e2", "--json")
        #expect(clickedPopup.status == 0, "stderr: \(clickedPopup.stderr)")
        let clickAction = try #require(try clickedPopup.envelope().data).decode(ActionResult.self)
        #expect(clickAction.tab == "t1")
        #expect(clickAction.openedTab == (try TabID(number: 2)))
        return openNav.generation
    }

    /// Snapshot and click directly on t2 without switching away from t1.
    private func verifyActingOnBackgroundTab(_ cli: CLI, server: FixtureServer) throws {
        let snap2Text = try cli.run("snapshot", "--tab", "t2")
        #expect(snap2Text.status == 0)
        #expect(snap2Text.stdout.hasPrefix("# snapshot gen=1 tab=t2 url=\(server.url("/popup.html"))"))

        let clickedOnT2 = try cli.run("click", "@e1", "--tab", "t2", "--snapshot", "--json")
        #expect(clickedOnT2.status == 0, "stderr: \(clickedOnT2.stderr)")
        let t2Action = try #require(try clickedOnT2.envelope().data).decode(ActionResult.self)
        #expect(t2Action.tab == "t2")
        #expect(t2Action.domChanged)
        let t2Snapshot = try #require(t2Action.snapshot)
        #expect(SnapshotRenderer.text(t2Snapshot).contains(#"- button "Popup clicked" @e1"#))

        // Keep t1 active while acting on t1.
        let filled = try cli.run("fill", "@e1", "still-t1")
        #expect(filled.status == 0, "stderr: \(filled.stderr)")
        #expect(try cli.run("get", "value", "@e1").stdout == "still-t1\n")
    }

    private func verifyTabListAndFailedNewTab(_ cli: CLI) throws {
        // List shows opener=t1 on t2 and t1 still active.
        let listRes = try cli.run("tab", "list", "--json")
        #expect(listRes.status == 0)
        let listed = try #require(try listRes.envelope().data).decode(TabListResult.self)
        #expect(listed.tabs.map(\.id) == [.first, try TabID(number: 2)])
        #expect(listed.tabs[0].active)
        #expect(!listed.tabs[1].active)
        #expect(listed.tabs[1].opener == .first)

        // Failed `tab new <url>` cleans up the new tab and leaves active tab t1 untouched.
        let failedNew = try cli.run("tab", "new", "http://127.0.0.1:1/", "--json")
        #expect(failedNew.status == ExitCode.navigation.rawValue)
        let failedErr = try #require(try failedNew.envelope().error)
        #expect(failedErr.code == .navigationFailed)
        #expect(failedErr.details?["tab"] != nil)
        let afterFailedList = try #require(try cli.run("tab", "list", "--json").envelope().data)
            .decode(TabListResult.self)
        #expect(afterFailedList.tabs.map(\.id) == [.first, try TabID(number: 2)])
        #expect(afterFailedList.tabs[0].active)
    }

    /// MRU fallback: t1 is active while popup t2 sits in background. Opening t4 then closing t4
    /// must return active status to previously active t1, not highest-ID background tab t2.
    private func verifyClosingNewTabRestoresPreviousTab(
        _ cli: CLI,
        server: FixtureServer,
        openGeneration: Int
    ) throws {
        let tab4 = try TabID(number: 4)
        let createdT4 = try cli.run("tab", "new", server.url("/inner.html"), "--json")
        #expect(createdT4.status == 0, "stderr: \(createdT4.stderr)")
        let createdT4Result = try #require(try createdT4.envelope().data).decode(TabNewResult.self)
        #expect(createdT4Result.tab.id == tab4)
        #expect(createdT4Result.tab.active)
        #expect(createdT4Result.navigated)
        #expect(try cli.run("get", "url").stdout == server.url("/inner.html") + "\n")

        let closedT4 = try cli.run("tab", "close", "t4", "--json")
        #expect(closedT4.status == 0)
        let closeT4Result = try #require(try closedT4.envelope().data).decode(TabCloseResult.self)
        #expect(closeT4Result.closedTab == tab4)
        #expect(closeT4Result.activeTab == .first)

        // Navigating another tab leaves t1's generation and refs untouched.
        let t1SnapAfterT3 = try cli.run("snapshot", "--json")
        let t1Snapshot = try #require(try t1SnapAfterT3.envelope().data).decode(Snapshot.self)
        #expect(t1Snapshot.generation == openGeneration)
    }

    private func verifySwitchCloseAndErrors(_ cli: CLI, server: FixtureServer) throws {
        // Explicit tab switch to popup t2, then close active t2 -> promotes opener t1.
        let switched = try cli.run("tab", "switch", "t2", "--json")
        #expect(switched.status == 0)
        let switchResult = try #require(try switched.envelope().data).decode(TabSwitchResult.self)
        #expect(switchResult.tab.id == (try TabID(number: 2)))
        #expect(try cli.run("get", "url").stdout == server.url("/popup.html") + "\n")

        let closedT2 = try cli.run("tab", "close", "--json")
        #expect(closedT2.status == 0)
        let closeT2Result = try #require(try closedT2.envelope().data).decode(TabCloseResult.self)
        #expect(closeT2Result.closedTab == (try TabID(number: 2)))
        #expect(closeT2Result.activeTab == .first)

        // Sole tab close fails with action_failed (exit 1); unknown tab fails with target_not_found (exit 4).
        let soleClose = try cli.run("tab", "close", "--json")
        #expect(soleClose.status == ExitCode.actionFailed.rawValue)
        #expect(try soleClose.envelope().error?.code == .actionFailed)

        let missingSwitch = try cli.run("tab", "switch", "t99", "--json")
        #expect(missingSwitch.status == ExitCode.targetNotFound.rawValue)
        #expect(try missingSwitch.envelope().error?.code == .targetNotFound)
    }
}
