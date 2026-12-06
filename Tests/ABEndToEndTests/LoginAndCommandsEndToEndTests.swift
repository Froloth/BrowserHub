import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Synchronization
import Testing

@Suite(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"), .serialized)
struct LoginAndCommandsEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private static var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
    }

    private func withServer<T>(
        onRequest: (@Sendable (FixtureRequest) -> Void)? = nil,
        _ body: (FixtureServer) async throws -> T
    ) async throws -> T {
        let server = try await FixtureServer.start(group: Self.group) { request in
            onRequest?(request)
            return FixturePages.handle(request)
        }
        do {
            let result = try await body(server)
            await server.stop()
            return result
        } catch {
            await server.stop()
            throw error
        }
    }

    @Test func headlessLoginFlowMatchesGoldenSnapshotsAndProtectsSecrets() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }

            let origin = "http://127.0.0.1:\(server.port)"
            let opened = try cli.run("open", server.url("/login"), "--json")
            #expect(opened.status == 0, "stderr: \(opened.stderr)")
            let openNav = try #require(try opened.envelope().data).decode(PageNavigationResult.self)
            #expect(openNav.navigated)
            #expect(openNav.generation == 2)

            let expectedInteractive = try String(
                contentsOf: Self.fixturesDirectory.appendingPathComponent("login.interactive.snap"),
                encoding: .utf8
            ).replacingOccurrences(of: "<SERVER_ORIGIN>", with: origin)
            let snapInteractive = try cli.run("snapshot")
            #expect(snapInteractive.status == 0)
            #expect(snapInteractive.stdout == expectedInteractive)

            let expectedFull = try String(
                contentsOf: Self.fixturesDirectory.appendingPathComponent("login.full.snap"),
                encoding: .utf8
            ).replacingOccurrences(of: "<SERVER_ORIGIN>", with: origin)
            let snapFull = try cli.run("snapshot", "--mode", "full")
            #expect(snapFull.status == 0)
            #expect(snapFull.stdout == expectedFull)

            let snapJSON = try cli.run("snapshot", "--json")
            #expect(snapJSON.status == 0)
            let decodedSnapshot = try #require(try snapJSON.envelope().data).decode(Snapshot.self)
            #expect(SnapshotRenderer.text(decodedSnapshot) == expectedInteractive)

            // Wrong password attempt shows an alert and never exposes the entered secret.
            #expect(try cli.run("fill", "@e1", "agent@example.test").status == 0)
            #expect(try cli.run("fill", "@e2", "wrong-secret-pass").status == 0)
            let failedLogin = try cli.run("click", "@e4", "--snapshot")
            #expect(failedLogin.status == 0)
            #expect(failedLogin.stdout.contains(#"- text "Invalid email or password""#))
            #expect(!failedLogin.stdout.contains("wrong-secret-pass"))

            // Valid credentials land on the protected dashboard.
            let retrySnap = try cli.run("snapshot")
            #expect(retrySnap.status == 0)
            #expect(try cli.run("fill", "@e1", "agent@example.test").status == 0)
            #expect(try cli.run("fill", "@e2", "correct-horse-battery-staple").status == 0)

            let filledSnap = try cli.run("snapshot")
            #expect(filledSnap.status == 0)
            #expect(filledSnap.stdout.contains(#"- textbox "Password" @e2 [password, filled"#))
            #expect(!filledSnap.stdout.contains("correct-horse-battery-staple"))

            let passwordGet = try cli.run("get", "value", "@e2", "--json")
            #expect(passwordGet.status == ExitCode.policyBlocked.rawValue)
            #expect(try passwordGet.envelope().error?.code == .policyBlocked)

            let passwordAttr = try cli.run("get", "attr", "@e2", "value", "--json")
            #expect(passwordAttr.status == ExitCode.policyBlocked.rawValue)
            #expect(try passwordAttr.envelope().error?.code == .policyBlocked)

            let passwordHTML = try cli.run("get", "html", "@e2", "--json")
            #expect(passwordHTML.status == ExitCode.policyBlocked.rawValue)
            #expect(try passwordHTML.envelope().error?.code == .policyBlocked)

            let formHTML = try cli.run("get", "html", "css=form")
            #expect(formHTML.status == 0)
            #expect(!formHTML.stdout.contains("correct-horse-battery-staple"))

            let submitted = try cli.run("press", "Enter", "--target", "@e2", "--snapshot", "--json")
            #expect(submitted.status == 0, "stderr: \(submitted.stderr)")
            let action = try #require(try submitted.envelope().data).decode(ActionResult.self)
            #expect(action.navigated)
            #expect(action.url == server.url("/dashboard"))
            #expect(action.generation > openNav.generation)

            // Old generation and missing old ref both fail with stale_ref (exit code 4).
            let staleGen = try cli.run("click", "@e1", "--gen", "\(openNav.generation)", "--json")
            #expect(staleGen.status == ExitCode.targetNotFound.rawValue)
            #expect(try staleGen.envelope().error?.code == .staleRef)

            let oldRef = try cli.run("fill", "@e2", "nope", "--json")
            #expect(oldRef.status == ExitCode.targetNotFound.rawValue)
            #expect(try oldRef.envelope().error?.code == .staleRef)

            #expect(try cli.run("get", "url").stdout == server.url("/dashboard") + "\n")
            #expect(try cli.run("get", "title").stdout == "Dashboard\n")
            #expect(try cli.run("get", "text", "css=#welcome").stdout == "Welcome, agent@example.test\n")
            #expect(try cli.run("eval", "document.title").stdout == "Dashboard\n")

            let shotPath = cli.home + "/dashboard.png"
            let shot = try cli.run("screenshot", "--output", shotPath, "--json")
            #expect(shot.status == 0)
            let shotData = try Data(contentsOf: URL(fileURLWithPath: shotPath))
            #expect(Array(shotData.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

            let inlineShot = try cli.run("screenshot", "--inline", "--json")
            let inlineResult = try #require(try inlineShot.envelope().data).decode(PageScreenshotResult.self)
            let inlineBytes = try #require(inlineResult.base64.flatMap { Data(base64Encoded: $0) })
            #expect(Array(inlineBytes.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

            let defaultShot = try cli.run("screenshot", "--json")
            #expect(defaultShot.status == 0, "stderr: \(defaultShot.stderr)")
            let defaultShotResult = try #require(try defaultShot.envelope().data).decode(PageScreenshotResult.self)
            let defaultShotPath = try #require(defaultShotResult.path)
            #expect(defaultShotPath.hasPrefix(cli.home + "/artifacts/default/"))
            #expect(FileManager.default.fileExists(atPath: defaultShotPath))

            let daemonLogPath = cli.home + "/logs/daemon.log"
            #expect(FileManager.default.fileExists(atPath: daemonLogPath))
            for logPath in [daemonLogPath, cli.home + "/sessions/default/browser.log"] {
                if FileManager.default.fileExists(atPath: logPath) {
                    let logText = try String(contentsOfFile: logPath, encoding: .utf8)
                    #expect(!logText.contains("wrong-secret-pass"))
                    #expect(!logText.contains("correct-horse-battery-staple"))
                }
            }

            #expect(try cli.run("session", "close").status == 0)
            #expect(FileManager.default.fileExists(atPath: defaultShotPath))
        }
    }

    @Test func namedProfilePersistsCookiesAndJanitorRecoversAfterSigkill() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }

            #expect(try cli.run("session", "open", "--profile", "work").status == 0)
            #expect(try cli.run("open", server.url("/login")).status == 0)
            _ = try cli.run("snapshot")
            #expect(try cli.run("fill", "@e1", "agent@example.test").status == 0)
            #expect(try cli.run("fill", "@e2", "correct-horse-battery-staple").status == 0)
            #expect(try cli.run("click", "@e4").status == 0)
            #expect(try cli.run("get", "url").stdout == server.url("/dashboard") + "\n")

            let beforeClose = try #require(try cli.run("session", "list", "--json").envelope().data)
                .decode(SessionListResult.self)
            let firstPID = try #require(beforeClose.sessions.first?.browser.pid)
            #expect(try cli.run("session", "close").status == 0)
            #expect(await CLI.waitUntilGone(pid: Int(firstPID), within: .seconds(10)) != nil)

            // Reopen the same persistent profile: cookie keeps the session signed in.
            #expect(try cli.run("session", "open", "--profile", "work").status == 0)
            #expect(try cli.run("open", server.url("/dashboard")).status == 0)
            #expect(try cli.run("get", "text", "css=#welcome").stdout == "Welcome, agent@example.test\n")

            // SIGKILL the daemon and immediately reopen the same named profile via janitor recovery.
            let daemon = try #require(try cli.run("daemon", "status", "--json").envelope().data?["daemon"])
                .decode(DaemonStatusResult.self)
            let secondPID = try #require(daemon.sessions.first?.browser.pid)
            #expect(CLI.signal("-9", pid: Int(daemon.pid)))
            #expect(await CLI.waitUntilGone(pid: Int(daemon.pid), within: .seconds(5)) != nil)

            let recovered = try cli.run("session", "open", "--profile", "work", "--json")
            #expect(recovered.status == 0, "stderr: \(recovered.stderr)")
            let reopened = try #require(try recovered.envelope().data).decode(SessionOpenResult.self)
            #expect(reopened.created)
            #expect(reopened.session.browser.pid != secondPID)
            #expect(await CLI.waitUntilGone(pid: Int(secondPID), within: .seconds(15)) != nil)

            #expect(try cli.run("open", server.url("/dashboard")).status == 0)
            #expect(try cli.run("get", "text", "css=#welcome").stdout == "Welcome, agent@example.test\n")
        }
    }

    @Test func contractErrorsHistoryWaitAndConcurrentQueueSerialization() async throws {
        let resetHit = Mutex(false)
        try await withServer(onRequest: { request in
            if request.path == "/reset" {
                resetHit.withLock { $0 = true }
            }
        }) { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }

            // Client-side validation errors return exit code 2 without starting a daemon.
            for args in [
                ["open", "javascript:alert(1)", "--json"],
                ["click", "@f1", "--json"],
                ["press", "BogusKey", "--json"],
                ["wait", "--json"],
                ["get", "url", "css=a", "--json"],
            ] {
                let res = try cli.run(args)
                #expect(res.status == ExitCode.usage.rawValue)
                #expect(try res.envelope().error?.code == .invalidArguments)
            }
            #expect(try cli.run("snapshot", "--json").status == ExitCode.session.rawValue)
            #expect(try cli.run("daemon", "status", "--json").envelope().data == ["running": false])

            // Unreachable endpoint yields exit code 5 (navigation_failed).
            let navErr = try cli.run("open", "http://127.0.0.1:1/", "--json")
            #expect(navErr.status == ExitCode.navigation.rawValue)
            #expect(try navErr.envelope().error?.code == .navigationFailed)

            // Controls page: timeout (3), target_not_found (4), action_failed (1), type, wait.
            #expect(try cli.run("open", server.url("/controls.html")).status == 0)
            #expect(try cli.run("wait", "--text", "never-here", "--timeout-ms", "150", "--json").status == ExitCode.timeout.rawValue)
            let badPredicate = try cli.run("wait", "--fn", "(((", "--timeout-ms", "200", "--json")
            #expect(badPredicate.status == ExitCode.usage.rawValue)
            #expect(try badPredicate.envelope().error?.code == .invalidArguments)
            let hungWait = try cli.run("wait", "--fn", "new Promise(() => {})", "--timeout-ms", "200", "--json")
            #expect(hungWait.status == ExitCode.timeout.rawValue)
            #expect(try hungWait.envelope().error?.code == .timeout)
            #expect(try cli.run("click", "css=#missing", "--timeout-ms", "150", "--json").status == ExitCode.targetNotFound.rawValue)
            #expect(try cli.run("click", "css=#disabled-btn", "--timeout-ms", "150", "--json").status == ExitCode.actionFailed.rawValue)

            #expect(try cli.run("type", "css=#type-box", "abc").status == 0)
            #expect(try cli.run("get", "text", "css=#typed-log").stdout == "abc\n")

            #expect(try cli.run("click", "css=#reveal-btn").status == 0)
            #expect(try cli.run("wait", "css=#delayed-msg", "--text", "Loaded async", "--timeout-ms", "3000").status == 0)

            // History navigation across pushState and full document load.
            #expect(try cli.run("open", server.url("/spa.html")).status == 0)
            #expect(try cli.run("click", "css=#push-btn").status == 0)
            #expect(try cli.run("get", "url").stdout == server.url("/spa.html?step=2") + "\n")
            #expect(try cli.run("click", "css=#next-link").status == 0)
            #expect(try cli.run("get", "url").stdout == server.url("/inner.html") + "\n")
            #expect(try cli.run("back").status == 0)
            #expect(try cli.run("get", "url").stdout == server.url("/spa.html?step=2") + "\n")
            #expect(try cli.run("forward").status == 0)
            #expect(try cli.run("get", "url").stdout == server.url("/inner.html") + "\n")
            #expect(try cli.run("reload").status == 0)
            #expect(try cli.run("get", "url").stdout == server.url("/inner.html") + "\n")

            // Two concurrent CLI eval requests on one session serialize cleanly in FIFO order.
            resetHit.withLock { $0 = false }
            let first = Task {
                try await cli.runAsync([
                    "eval",
                    "fetch('/reset').then(() => new Promise(r => setTimeout(() => { window.__q = (window.__q || []).concat(['first']); r('1'); }, 150)))",
                ])
            }
            let waitStart = ContinuousClock.now
            while !resetHit.withLock({ $0 }) {
                if ContinuousClock.now - waitStart > .seconds(5) {
                    Issue.record("first eval did not hit /reset within 5s")
                    break
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            let second = Task {
                try await cli.runAsync([
                    "eval",
                    "(window.__q = (window.__q || []).concat(['second'])).join(',')",
                ])
            }

            let firstResult = try await first.value
            let secondResult = try await second.value

            #expect(firstResult.status == 0)
            #expect(secondResult.status == 0)
            #expect(firstResult.stdout == "1\n")
            #expect(secondResult.stdout == "first,second\n")
        }
    }
}
