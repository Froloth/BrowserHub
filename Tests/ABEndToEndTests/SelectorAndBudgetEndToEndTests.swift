import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

/// `text=` / `role=` targets and the snapshot budget options through the real CLI, daemon and browser.
@Suite(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"), .serialized)
struct SelectorAndBudgetEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private func withLab(_ body: (CLI) throws -> Void) async throws {
        let server = try await FixtureServer.start(group: Self.group)
        let cli = CLI(browser: .real)
        do {
            let opened = try cli.run("open", server.url("/selectors-and-budgets.html"))
            #expect(opened.status == 0, "stderr: \(opened.stderr)")
            try body(cli)
            cli.cleanUp()
            await server.stop()
        } catch {
            cli.cleanUp()
            await server.stop()
            throw error
        }
    }

    @Test func selectorsDriveActionsAndQueries() async throws {
        try await withLab { cli in
            #expect(try cli.run("fill", #"role=textbox[name="Full name"]"#, "Grace").status == 0)
            let clicked = try cli.run("click", "text=save profile")
            #expect(clicked.status == 0, "stderr: \(clicked.stderr)")
            #expect(try cli.run("get", "text", "css=#status").stdout == "Saved Grace\n")
            #expect(try cli.run("get", "count", "role=button").stdout == "10\n")
            #expect(try cli.run("get", "count", "role=heading[level=2]").stdout == "2\n")
            #expect(try cli.run("get", "text", "text=welcome").stdout == "Welcome to the selector lab\n")

            #expect(try cli.run("click", "role=button[name='Shadow action']").status == 0)
            #expect(try cli.run("wait", "text=Shadow clicked", "--timeout-ms", "5000").status == 0)
            #expect(try cli.run("click", #"text="Cross frame action""#).status == 0)
            #expect(try cli.run("wait", "role=button[name=cross clicked]", "--timeout-ms", "5000").status == 0)
            #expect(try cli.run("fill", "role=textbox[name='Same field']", "framed").status == 0)
            #expect(try cli.run("get", "value", "role=textbox[name='Same field']").stdout == "framed\n")

            let missing = try cli.run("click", "text=No such text", "--timeout-ms", "300", "--json")
            #expect(missing.status == ExitCode.targetNotFound.rawValue)
            #expect(try missing.envelope().error?.code == .targetNotFound)
            for bad in ["role=Button", "text=", #"role=button[name="open]"#, "role=button[size=2]"] {
                let usage = try cli.run("click", bad, "--json")
                #expect(usage.status == ExitCode.usage.rawValue, "\(bad)")
                #expect(try usage.envelope().error?.code == .invalidArguments)
            }
        }
    }

    @Test func depthTokensAndScope() async throws {
        try await withLab { cli in
            // The first snapshot of the page, so no ref exists yet beyond what it delivers.
            let shallow = try cli.run("snapshot", "--depth", "1")
            #expect(shallow.status == 0)
            #expect(shallow.stdout.contains("- iframe \"Same frame\" @f1:\n  … 2 more (use --scope @f1)\n"))
            let highest = shallow.stdout.matches(of: /@e(\d+)/).compactMap { Int($0.output.1) }.max() ?? 0
            let cut = try cli.run("click", "@e\(highest + 1)", "--timeout-ms", "300", "--json")
            #expect(cut.status == ExitCode.targetNotFound.rawValue)
            #expect(try cut.envelope().error?.code == .staleRef)

            let scoped = try cli.run("snapshot", "--scope", "@f1")
            #expect(scoped.status == 0)
            let frameButton = try #require(scoped.stdout.firstMatch(of: /- button "Same frame action" (@e\d+)/))
            #expect(try cli.run("click", String(frameButton.output.1)).status == 0)
            #expect(try cli.run("wait", "text=Same clicked", "--timeout-ms", "5000").status == 0)

            for budget in [40, 60, 150] {
                let small = try cli.run("snapshot", "--mode", "full", "--max-tokens", "\(budget)")
                #expect(small.status == 0)
                #expect(small.stdout.utf8.count <= budget * 4, "budget \(budget)")
                #expect(small.stdout.contains(" more ("))
            }
            for bad in [["--depth", "0"], ["--max-tokens", "0"], ["--scope", "@x1"], ["--scope", "@e999"]] {
                let usage = try cli.run(["snapshot"] + bad)
                #expect(usage.status != 0, "\(bad)")
            }
        }
    }

    @Test func viewportFollowsScrolling() async throws {
        try await withLab { cli in
            let top = try cli.run("snapshot", "--viewport", "--mode", "full")
            #expect(top.status == 0, "stderr: \(top.stderr)")
            #expect(top.stdout.contains(#"- button "Clip top""#))
            #expect(!top.stdout.contains("Clip hidden"))
            #expect(!top.stdout.contains("Far away button"))
            #expect(try cli.run("eval", "document.getElementById('far').scrollIntoView(); 1").status == 0)
            let far = try cli.run("snapshot", "--viewport")
            #expect(far.stdout.contains(#"- button "Far away button" @e"#))
            #expect(!far.stdout.contains("Clip top"))
        }
    }

    @Test func textModeAndDiff() async throws {
        try await withLab { cli in
            let text = try cli.run("snapshot", "--mode", "text")
            #expect(text.status == 0)
            #expect(text.stdout.contains("\n# Selector lab\n"))
            #expect(text.stdout.contains("Secret code: [password, filled]"))
            #expect(!text.stdout.contains("s3cr3t-value"))
            #expect(!text.stdout.contains("@e"))

            let baseline = try cli.run("snapshot", "--diff", "--mode", "full")
            #expect(baseline.stdout.contains(" diff=changed\n+ heading \"Selector lab\""))
            let same = try cli.run("snapshot", "--diff", "--mode", "full")
            #expect(same.stdout.contains(" diff=unchanged\n(no changes since last snapshot"))

            #expect(try cli.run("click", "text=Add fruit").status == 0)
            #expect(try cli.run("click", "role=button[name='Remove fruit']").status == 0)
            let changed = try cli.run("snapshot", "--diff", "--mode", "full")
            #expect(changed.stdout.contains(" diff=changed\n"))
            #expect(changed.stdout.contains("\n+ text \"Durian\"\n"))
            #expect(changed.stdout.contains("\n- text \"Apple\"\n"))

            for bad in [["--diff", "--mode", "text"], ["--diff", "--scope", "@f1"]] {
                let usage = try cli.run(["snapshot"] + bad + ["--json"])
                #expect(usage.status == ExitCode.usage.rawValue, "\(bad)")
                #expect(try usage.envelope().error?.code == .invalidArguments)
            }
        }
    }
}
