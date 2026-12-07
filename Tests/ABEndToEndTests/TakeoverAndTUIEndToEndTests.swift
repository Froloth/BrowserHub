import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

/// `request-human`, `takeover`, `handback` and `wait --for human-done` through the real CLI and daemon,
/// and the pause at a gate page. No test answers a gate: every one only reads it or leaves it.
@Suite(.serialized)
struct TakeoverEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private static func controlEvents(_ cli: CLI) throws -> [SessionEvent] {
        let listed = try cli.run("events", "--kinds", "control.requested,control.taken,control.released")
        #expect(listed.status == 0, "stderr: \(listed.stderr)")
        return try listed.stdout.split(separator: "\n").map { line in
            try JSONCoding.decode(SessionEvent.self, from: Array(line.utf8))
        }
    }

    private static func failure(_ result: CLI.Result) throws -> ABError {
        try #require(try result.envelope().error, "stdout: \(result.stdout) stderr: \(result.stderr)")
    }

    @Test(arguments: TestBrowser.available)
    func aRequestForAPersonCanBeWaitedForAndWithdrawn(browser: TestBrowser) throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        #expect(try cli.run("takeover", "--json").status == ExitCode.session.rawValue)
        #expect(try cli.run("session", "open").status == 0)

        // The agent controls a new session: nothing to wait for and nothing to hand back.
        #expect(try cli.run("wait", "--for", "human-done").stdout == "the agent already controls default\n")
        #expect(try cli.run("handback", "--json").status == ExitCode.usage.rawValue)
        #expect(try cli.run("takeover", "--owner", "not a token", "--json").status == ExitCode.usage.rawValue)
        #expect(try cli.run("wait", "--for", "human-done", "--text", "x").status == ExitCode.usage.rawValue)
        #expect(try cli.run("wait", "--for", "godot", "--json").status == ExitCode.usage.rawValue)

        let asked = try cli.run("request-human", "--reason", "need the 2FA code")
        #expect(asked.stdout == "a person was asked to take over default: need the 2FA code\n", "\(asked.stderr)")
        let unanswered = try cli.run("wait", "--for", "human-done", "--timeout-ms", "200", "--json")
        #expect(unanswered.status == ExitCode.humanRequired.rawValue)
        #expect(try Self.failure(unanswered).details?["control"] == "handoffRequested")
        #expect(try cli.run("handback").stdout == "the agent controls default again (url unchanged)\n")
        let events = try Self.controlEvents(cli)
        #expect(events.map(\.kind) == [.controlRequested, .controlReleased])
        #expect(events.first?.text == "agentRequested: need the 2FA code")
        #expect(events.last?.urlChanged == false)
    }

    @Test(arguments: TestBrowser.available)
    func aTakenLeaseHoldsTheAgentBackUntilHandback(browser: TestBrowser) async throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        #expect(try cli.run("session", "open").status == 0)
        let taken = try cli.run("takeover", "--json")
        #expect(taken.status == 0, "\(taken.stdout) \(taken.stderr)")
        let takeover = try #require(try taken.envelope().data).decode(ControlTakeoverResult.self)
        #expect(takeover.changed)
        #expect(takeover.state == .humanControl)
        #expect(!takeover.relaunched)
        #expect(takeover.headless)
        #expect(try cli.run("takeover").stdout == "already under your control: default\n")
        #expect(try cli.run("takeover", "--owner", "tui-1", "--json").status == ExitCode.humanRequired.rawValue)
        #expect(try cli.run("handback", "--owner", "tui-1", "--json").status == ExitCode.humanRequired.rawValue)

        // A command of the agent that changes the page waits its timeout, then exits 7.
        let clock = ContinuousClock()
        let started = clock.now
        let blocked = try cli.run("click", "@e1", "--timeout-ms", "300", "--json")
        #expect(blocked.status == ExitCode.humanRequired.rawValue, "\(blocked.stdout) \(blocked.stderr)")
        let refusal = try Self.failure(blocked)
        #expect(refusal.code == .humanRequired)
        #expect(refusal.retryable)
        #expect(refusal.details?["control"] == "humanControl")
        #expect(clock.now - started >= .milliseconds(300))

        async let waiting = cli.runAsync(["wait", "--for", "human-done", "--timeout-ms", "30000"])
        try await Task.sleep(for: .milliseconds(1500))
        let returned = try #require(try cli.run("handback", "--json").envelope().data)
            .decode(ControlHandbackResult.self)
        #expect(returned.state == .agentControl)
        #expect(!returned.forced)
        #expect(!returned.urlChanged)
        #expect(try await waiting.stdout == "human done; the agent controls default again (url unchanged)\n")

        // A lease left behind by another owner is recovered with --force.
        #expect(try cli.run("takeover", "--owner", "tui-1").stdout == "a person controls default\n")
        #expect(try cli.run("handback", "--json").status == ExitCode.humanRequired.rawValue)
        let forced = try #require(try cli.run("handback", "--force", "--json").envelope().data)
            .decode(ControlHandbackResult.self)
        #expect(forced.forced)
        #expect(forced.state == .agentControl)

        let events = try Self.controlEvents(cli)
        #expect(events.map(\.kind) == [.controlTaken, .controlReleased, .controlTaken, .controlReleased])
        #expect(events.filter { $0.kind == .controlReleased }.map(\.urlChanged) == [false, false])
        let raw = try cli.run("events").stdout
        #expect(!raw.contains("tui-1"))
    }

    @Test func takeoverHeadedAsksForARelaunchAndLeavesTheLeaseAloneWhenItFails() throws {
        // Only the stand-in browser runs headed, so no test opens a window. It cannot open tabs, so a
        // relaunch of it always fails: this test sees the relaunch asked for and the lease given back.
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        #expect(try cli.run("session", "open").status == 0)
        let direct = try cli.run("session", "relaunch", "--headed", "--json")
        let failed = try cli.run("takeover", "--headed", "--json")
        #expect(failed.status == ExitCode.browser.rawValue, "\(failed.stdout) \(failed.stderr)")
        #expect(try Self.failure(failed) == (try Self.failure(direct)))
        // Without the window the person asked for, nobody took over.
        #expect(try Self.controlEvents(cli).isEmpty)
        #expect(try cli.run("wait", "--for", "human-done").stdout == "the agent already controls default\n")
        #expect(try cli.run("session", "close").status == 0)

        // A session that already has a window is taken over as it is.
        #expect(try cli.run("session", "open", "--headed").status == 0)
        let taken = try cli.run("takeover", "--headed", "--json")
        #expect(taken.status == 0, "\(taken.stdout) \(taken.stderr)")
        let takeover = try #require(try taken.envelope().data).decode(ControlTakeoverResult.self)
        #expect(takeover.changed)
        #expect(!takeover.relaunched)
        #expect(!takeover.headless)
        #expect(takeover.state == .humanControl)
        let blocked = try cli.run("click", "@e1", "--timeout-ms", "200", "--json")
        #expect(blocked.status == ExitCode.humanRequired.rawValue, "\(blocked.stdout) \(blocked.stderr)")

        // Closing the session ends the lease with it.
        #expect(try cli.run("session", "close").status == 0)
        #expect(try cli.run("handback", "--json").status == ExitCode.session.rawValue)
        #expect(try cli.run("session", "open").status == 0)
        #expect(try cli.run("wait", "--for", "human-done").stdout == "the agent already controls default\n")
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aGatePausesTheAgentUntilAPersonTakesOverOrTheAgentLeaves() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        let gateURL = server.url("/gate.html")
        let opened = try cli.run("open", gateURL, "--json")
        #expect(opened.status == ExitCode.humanRequired.rawValue, "\(opened.stdout) \(opened.stderr)")
        let pause = try Self.failure(opened)
        #expect(pause.code == .humanRequired)
        #expect(pause.details?["gate"] == "captcha")
        #expect(pause.details?["marker"] == "data-ab-gate")
        #expect(pause.details?["control"] == "handoffRequested")

        // Commands that act inside the page are refused at once and never reach it.
        for arguments in [["click", "css=#away"], ["eval", "document.title = 'touched'"], ["press", "Enter"]] {
            let refused = try cli.run(arguments + ["--timeout-ms", "20000", "--json"])
            #expect(refused.status == ExitCode.humanRequired.rawValue, "\(arguments): \(refused.stdout)")
            #expect(try Self.failure(refused).retryable == false, "\(arguments)")
        }
        // Looking again finds the same gate, and asks for a person only once.
        #expect(try cli.run("snapshot", "--json").status == ExitCode.humanRequired.rawValue)
        #expect(try cli.run("get", "url").stdout == "\(gateURL)\n")
        #expect(try cli.run("get", "title").stdout == "Security check\n")
        let requested = try Self.controlEvents(cli)
        #expect(requested.map(\.kind) == [.controlRequested])
        #expect(requested.first?.gate == GateInfo(kind: .captcha, marker: "data-ab-gate", tab: .first))
        #expect(requested.first?.text == "gateDetected: captcha")

        // A person takes over: the agent may look, and gets the session back as it was.
        #expect(try cli.run("takeover").stdout == "a person controls default\n")
        #expect(try cli.run("snapshot").status == 0)
        let returned = try #require(try cli.run("handback", "--json").envelope().data)
            .decode(ControlHandbackResult.self)
        #expect(!returned.urlChanged)
        #expect(returned.clearedTabs == 1)

        // The gate is still there, so the agent is paused again; leaving it withdraws the request.
        #expect(try cli.run("snapshot", "--json").status == ExitCode.humanRequired.rawValue)
        let left = try cli.run("open", server.url("/controls.html"))
        #expect(left.status == 0, "\(left.stdout) \(left.stderr)")
        #expect(try cli.run("wait", "--for", "human-done").stdout == "the agent already controls default\n")
        #expect(try cli.run("click", "css=#reveal-btn").status == 0)
        let all = try Self.controlEvents(cli)
        #expect(all.map(\.kind) == [
            .controlRequested, .controlTaken, .controlReleased, .controlRequested, .controlReleased
        ])
        #expect(all.last?.urlChanged == true)
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func handbackClearsRefsAndSaysOnlyWhetherTheURLChanged() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        // An ordinary sign-in form is not a gate.
        #expect(try cli.run("open", server.url("/login")).status == 0)
        let before = try #require(try cli.run("snapshot", "--json").envelope().data).decode(Snapshot.self)
        // Stands in for the person: the page moves on by itself while the person has control.
        let moveLater = "setTimeout(() => { location.href = '/controls.html?token=s3cret' }, 2000); 1"
        #expect(try cli.run("eval", moveLater).status == 0)
        #expect(try cli.run("takeover").status == 0)

        let blocked = try cli.run("fill", "@e1", "agent@example.test", "--timeout-ms", "300", "--json")
        #expect(blocked.status == ExitCode.humanRequired.rawValue, "\(blocked.stdout) \(blocked.stderr)")
        // Reading is not held back.
        #expect(try cli.run("wait", "--url", "controls.html", "--timeout-ms", "20000").status == 0)

        async let waiting = cli.runAsync(["wait", "--for", "human-done", "--timeout-ms", "30000"])
        try await Task.sleep(for: .milliseconds(1500))
        let returned = try #require(try cli.run("handback", "--json").envelope().data)
            .decode(ControlHandbackResult.self)
        #expect(returned.urlChanged)
        #expect(returned.clearedTabs == 1)
        #expect(try await waiting.stdout == "human done; the agent controls default again (url changed)\n")

        // Refs from before the takeover are gone, with or without the generation they came from.
        let stale = try cli.run("click", "@e1", "--json")
        #expect(stale.status == ExitCode.targetNotFound.rawValue, "\(stale.stdout) \(stale.stderr)")
        #expect(try Self.failure(stale).code == .staleRef)
        let pinned = try cli.run("click", "@e1", "--gen", String(before.generation), "--json")
        #expect(try Self.failure(pinned).code == .staleRef)
        let after = try cli.run("snapshot").stdout
        let line = try #require(after.split(separator: "\n").first { $0.contains(#""Type box" @e"#) })
        let ref = try #require(line.split(separator: " ").first { $0.hasPrefix("@e") })
        let fresh = try cli.run("fill", String(ref), "typed after handback", "--json")
        #expect(fresh.status == 0, "\(fresh.stdout) \(fresh.stderr)")
        #expect(try cli.run("get", "text", "css=#typed-log").stdout == "typed after handback\n")

        let events = try cli.run("events", "--kinds", "control.taken,control.released").stdout
        #expect(events.split(separator: "\n").count == 2)
        #expect(events.contains(#""urlChanged":true"#))
        #expect(!events.contains("http"))
        #expect(!events.contains("s3cret"))
        #expect(!events.contains("cli"))
    }
}
