import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

/// JavaScript dialogs, the session policy, and secret fill input through the real CLI and daemon.
@Suite(.serialized)
struct DialogPolicyAndSecretEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private func withServer(_ body: (FixtureServer) async throws -> Void) async throws {
        let server = try await FixtureServer.start(group: Self.group)
        do {
            try await body(server)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    /// Policy checks that run before the browser is asked anything, so the stand-in browser is enough.
    @Test(arguments: TestBrowser.available)
    func policyBlocksEvalAndListedHostsBeforeNavigation(browser: TestBrowser) throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        let opened = try cli.run(
            "session", "open", "--allow-domain", "127.0.0.1", "--allow-domain", "*.example.test",
            "--deny-domain", "blocked.example.test", "--no-eval", "--json")
        #expect(opened.status == 0, "stderr: \(opened.stderr)")
        let info = try #require(try opened.envelope().data).decode(SessionOpenResult.self).session
        #expect(info.policy?.allowDomains == ["127.0.0.1", "*.example.test"])
        #expect(info.policy?.allowEval == false)

        let evalResult = try cli.run("eval", "1 + 1", "--json")
        #expect(evalResult.status == ExitCode.policyBlocked.rawValue)
        #expect(try evalResult.envelope().error?.code == .policyBlocked)
        let predicate = try cli.run("wait", "--fn", "true", "--json")
        #expect(predicate.status == ExitCode.policyBlocked.rawValue)

        for url in ["https://blocked.example.test/", "https://elsewhere.test/", "http://localhost:9/"] {
            let blocked = try cli.run("open", url, "--json")
            #expect(blocked.status == ExitCode.policyBlocked.rawValue, "\(url)")
            #expect(try blocked.envelope().error?.code == .policyBlocked)
            let tab = try cli.run("tab", "new", url, "--json")
            #expect(tab.status == ExitCode.policyBlocked.rawValue, "\(url)")
        }

        let other = try cli.run("session", "open", "--deny-domain", "x.test", "--json")
        #expect(other.status == ExitCode.usage.rawValue)
        #expect(try other.envelope().error?.message.contains("different policy") == true)
        #expect(try cli.run("session", "open").status == 0)

        let badPattern = try cli.run("session", "open", "--session", "p2", "--allow-domain", "https://a.test", "--json")
        #expect(badPattern.status == ExitCode.usage.rawValue)
    }

    @Test(arguments: TestBrowser.available)
    func policyFromTheEnvironmentAppliesToSessionsTheCommandStarts(browser: TestBrowser) throws {
        var cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        cli.extraEnvironment["FROLOTH_BROWSER_DENY_DOMAINS"] = "denied.test"
        cli.extraEnvironment["FROLOTH_BROWSER_NO_EVAL"] = "1"
        let blocked = try cli.run("open", "https://denied.test/", "--json")
        #expect(blocked.status == ExitCode.policyBlocked.rawValue)
        let listed = try #require(try cli.run("session", "list", "--json").envelope().data)
            .decode(SessionListResult.self)
        #expect(listed.sessions.first?.policy?.denyDomains == ["denied.test"])
        #expect(listed.sessions.first?.policy?.allowEval == false)
        #expect(try cli.run("eval", "1").status == ExitCode.policyBlocked.rawValue)
    }

    @Test(arguments: TestBrowser.available)
    func secretFillRejectsAmbiguousAndMissingSources(browser: TestBrowser) throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        let cases: [[String]] = [
            ["fill", "css=#pw"],
            ["fill", "css=#pw", "value", "--secret-stdin"],
            ["fill", "css=#pw", "value", "--secret-env", "AB_E2E_SECRET"],
            ["fill", "css=#pw", "--secret-stdin", "--secret-env", "AB_E2E_SECRET"],
            ["fill", "css=#pw", "--secret-env", "AB_E2E_UNSET_SECRET"],
            ["fill", "css=#pw", "--secret-env", "1BAD"]
        ]
        for arguments in cases {
            let result = try cli.run(arguments + ["--json"], standardInput: Data("leaked-secret\n".utf8))
            #expect(result.status == ExitCode.usage.rawValue, "\(arguments)")
            #expect(try result.envelope().error?.code == .invalidArguments)
            #expect(!result.stdout.contains("leaked-secret"))
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func dialogsAreReportedAndAnsweredThroughTheCLI() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/dialogs.html")).status == 0)

            let clicked = try cli.run("click", "css=#prompt", "--timeout-ms", "20000", "--json")
            #expect(clicked.status == 0, "stderr: \(clicked.stderr)")
            let action = try #require(try clicked.envelope().data).decode(ActionResult.self)
            #expect(action.dialog?.kind == .prompt)
            #expect(action.dialog?.defaultPrompt == "Grace")

            let status = try cli.run("dialog", "status")
            #expect(status.stdout.hasPrefix("t1 prompt \"Your name?\" default=\"Grace\""))
            let blocked = try cli.run("snapshot", "--json")
            #expect(blocked.status == ExitCode.actionFailed.rawValue)
            #expect(try blocked.envelope().error?.hint?.contains("dialog accept") == true)

            let accepted = try cli.run("dialog", "accept", "--text", "Ada", "--json")
            #expect(accepted.status == 0, "stderr: \(accepted.stderr)")
            let handled = try #require(try accepted.envelope().data).decode(DialogHandleResult.self)
            #expect(handled.accepted)
            #expect(handled.handled.kind == .prompt)
            #expect(try cli.run("get", "text", "css=#out").stdout == "prompt:Ada\n")
            #expect(try cli.run("dialog", "status").stdout == "no dialog in t1\n")

            let evaluated = try cli.run("eval", "confirm('Really?')")
            #expect(evaluated.status == 0)
            #expect(evaluated.stdout.hasPrefix("null\ndialog confirm \"Really?\""))
            #expect(try cli.run("dialog", "dismiss").stdout.hasPrefix("dismissed confirm"))
            let none = try cli.run("dialog", "dismiss", "--json")
            #expect(none.status == ExitCode.targetNotFound.rawValue)
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func redirectsToBlockedHostsFailAndLeaveTheTabBlank() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("session", "open", "--allow-domain", "127.0.0.1").status == 0)
            #expect(try cli.run("open", server.url("/inner.html")).status == 0)

            let target = server.url("/inner.html", host: "localhost")
            let encoded = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let redirected = try cli.run("open", server.url("/redirect?to=" + encoded), "--json")
            #expect(redirected.status == ExitCode.policyBlocked.rawValue)
            let error = try #require(try redirected.envelope().error)
            #expect(error.code == .policyBlocked)
            #expect(error.message.contains("localhost is not on the allowlist"))
            #expect(try cli.run("get", "url").stdout == "about:blank\n")

            // The previous history entry is the blocked host: it is refused before it is opened.
            let back = try cli.run("back", "--json")
            #expect(back.status == ExitCode.policyBlocked.rawValue)
            #expect(try back.envelope().error?.message.contains("localhost") == true)
            #expect(try cli.run("get", "url").stdout == "about:blank\n")
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func secretsFromStdinAndEnvironmentLogInWithoutLeaking() async throws {
        try await withServer { server in
            var cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/login")).status == 0)
            #expect(try cli.run("fill", "css=input[name=email]", "agent@example.test").status == 0)
            let fromStdin = try cli.run(
                ["fill", "css=input[name=password]", "--secret-stdin", "--json"],
                standardInput: Data("correct-horse-battery-staple\r\n".utf8))
            #expect(fromStdin.status == 0, "stderr: \(fromStdin.stderr)")
            #expect(!fromStdin.stdout.contains("correct-horse"))
            let readBack = try cli.run("get", "value", "css=input[name=password]", "--json")
            #expect(readBack.status == ExitCode.policyBlocked.rawValue)
            #expect(try cli.run("eval", "document.querySelector('input[name=password]').value.length").stdout == "28\n")

            cli.extraEnvironment["AB_E2E_SECRET"] = "correct-horse-battery-staple"
            #expect(try cli.run("fill", "css=input[name=password]", "--secret-env", "AB_E2E_SECRET").status == 0)
            #expect(try cli.run("press", "Enter", "--target", "css=input[name=password]").status == 0)
            #expect(try cli.run("get", "url").stdout == server.url("/dashboard") + "\n")

            for logPath in [cli.home + "/logs/daemon.log", cli.home + "/sessions/default/browser.log"]
            where FileManager.default.fileExists(atPath: logPath) {
                #expect(!(try String(contentsOfFile: logPath, encoding: .utf8)).contains("correct-horse"))
            }
        }
    }
}
