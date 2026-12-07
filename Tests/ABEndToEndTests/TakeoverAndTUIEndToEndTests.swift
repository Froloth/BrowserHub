import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import TerminalDriver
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

/// What a terminal shows after the bytes the TUI wrote. Empty while the last read ends inside a character.
private enum TerminalScreen {
    static func text(of bytes: [UInt8], cols: Int = 120, rows: Int = 40) -> String {
        var cells = Array(repeating: Array(repeating: Character(" "), count: cols), count: rows)
        var (row, column) = (0, 0)
        var scalars = Substring(String(bytes: bytes, encoding: .utf8) ?? "").unicodeScalars
        while let scalar = scalars.popFirst() {
            guard scalar == "\u{1B}" else {
                guard scalar.value >= 0x20 else { continue }
                if row < rows, column < cols { cells[row][column] = Character(scalar) }
                column += 1
                continue
            }
            guard scalars.popFirst() == "[" else { continue }
            let parameters = String(String.UnicodeScalarView(scalars.prefix { !("@"..."~").contains($0) }))
            scalars = scalars.dropFirst(parameters.unicodeScalars.count)
            guard scalars.popFirst() == "H" else { continue }
            let position = parameters.split(separator: ";").compactMap { Int($0) }
            (row, column) = ((position.first ?? 1) - 1, (position.dropFirst().first ?? 1) - 1)
        }
        return cells.map { String($0) }.joined(separator: "\n")
    }
}

/// `froloth-browser tui` on a pseudo-terminal: what a person types and every byte that comes back.
private final class TUITerminal {
    let process = Process()
    private let pty: PtyPair
    private(set) var output: [UInt8] = []

    init(cli: CLI) throws {
        pty = try PtyPair(cols: 120, rows: 40)
        var environment = ProcessInfo.processInfo.environment.merging(cli.extraEnvironment) { _, extra in extra }
        environment["FROLOTH_BROWSER_HOME"] = cli.home
        for name in ["FROLOTH_BROWSER_SOCKET", "FROLOTH_BROWSER_SESSION"] { environment[name] = nil }
        let terminal = FileHandle(fileDescriptor: pty.ttyFD, closeOnDealloc: false)
        process.executableURL = CLI.productsDirectory.appendingPathComponent("froloth-browser")
        process.arguments = ["tui"]
        process.environment = environment
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func type(_ text: String) throws { try pty.writePrimary(Array(text.utf8)) }

    /// Reads until the screen shows `text`, or with nil until the process ended. Returns the screen.
    @discardableResult
    func waitFor(_ text: String?) throws -> String {
        let deadline = ContinuousClock.now + .seconds(30)
        while true {
            output += try pty.readPrimary(timeoutMs: 50)
            let screen = TerminalScreen.text(of: output)
            if text.map(screen.contains) ?? !process.isRunning { return screen }
            guard ContinuousClock.now < deadline else {
                throw ABError(.timeout, "the TUI never showed \(text ?? "its end"):\n\(screen)")
            }
        }
    }
}

/// The TUI on a real terminal and the pixel view on the wire, both against a real browser.
@Suite(.serialized)
struct TUIEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private static let secret = "correct-horse-battery-staple"

    /// Calls one MCP tool through `froloth-browser mcp` and returns its decoded answer.
    private static func tool(_ name: String, _ arguments: JSONValue, cli: CLI) throws -> JSONValue {
        let call: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": .string(name), "arguments": arguments]
        ]
        let ran = try cli.run(["mcp"], standardInput: Data(try JSONCoding.encode(call) + [0x0A]))
        let reply = try JSONCoding.decode(JSONValue.self, from: Array(ran.stdout.utf8))
        let content = try #require(reply["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        return try JSONCoding.decode(JSONValue.self, from: Array(content.utf8))
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aPersonAtTheTUISignsInAndTheSecretIsNeverEchoed() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        #expect(try cli.run("open", server.url("/login")).status == 0)
        let tui = try TUITerminal(cli: cli)
        defer { if tui.process.isRunning { tui.process.terminate() } }

        try tui.waitFor("[e4] button \"Continue\"")
        try tui.type("t")
        try tui.waitFor("HUMAN CONTROL: you drive this session")
        try tui.type("j\r")
        try tui.waitFor("fill @e1 textbox \"Email\"")
        try tui.type("agent@example.test\r")
        try tui.waitFor("human typed 18 chars into @e1 [redacted]")
        try tui.type("j\r")
        #expect(try tui.waitFor("fill @e2 textbox \"Password\"").contains("masked input"))
        try tui.type(Self.secret)
        let masked = try tui.waitFor(String(repeating: "•", count: Self.secret.count))
        try tui.type("\r")
        let sent = try tui.waitFor("human typed 28 chars into @e2 [redacted]")
        try tui.type("jj\r")
        let signedIn = try tui.waitFor("/dashboard")
        try tui.type("q")
        try tui.waitFor(nil)
        #expect(tui.process.terminationStatus == 0)
        // The page took the text: only the right password reaches the dashboard. Quitting handed back.
        #expect(try cli.run("wait", "--for", "human-done").stdout == "the agent already controls default\n")
        #expect(try cli.run("get", "text", "css=#welcome").stdout == "Welcome, agent@example.test\n")
        // No byte the terminal received and no event carries the secret, whole or in part.
        let events = try cli.run("events").stdout
        #expect(events.contains("human typed 28 chars into @e2 [redacted]"))
        let written = try #require(String(bytes: tui.output, encoding: .utf8))
        for surface in [written, events, masked, sent, signedIn] {
            #expect(!surface.contains("correct-horse") && !surface.contains("battery-staple"))
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func thePixelViewStreamsFramesAndForwardsTheMouse() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        #expect(try cli.run("open", server.url("/controls.html")).status == 0)
        let listen = "document.body.style.height = '4000px'; "
            + "addEventListener('click', e => { document.title = 'clicked ' + e.clientX + ',' + e.clientY }); 1"
        #expect(try cli.run("eval", listen).status == 0)
        let click: JSONValue = ["session": "default", "owner": "pixel-1", "action": "mouseClick", "x": 120, "y": 80]
        let wheel: JSONValue = [
            "session": "default", "owner": "pixel-1", "action": "mouseScroll", "x": 200, "y": 200, "deltaY": 600
        ]
        // The pointer belongs to the person who holds the lease.
        #expect(try Self.tool("control_humanInput", click, cli: cli)["code"] == "policy_blocked")
        #expect(try cli.run("takeover", "--owner", "pixel-1").status == 0)

        let start: JSONValue = ["session": "default", "action": "start", "maxWidth": 800, "maxHeight": 600]
        let first = try Self.tool("page_screencast", start, cli: cli).decode(ScreencastResult.self)
        let png = try #require(first.imageBase64.flatMap { Data(base64Encoded: $0) }.map { Array($0) })
        try #require(png.count > 24 && Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // The size in the answer is the one in the IHDR chunk of the picture: two big-endian numbers.
        let size = [png[16..<20], png[20..<24]].map { $0.reduce(0) { $0 << 8 | Int($1) } }
        #expect(size[0] == first.pixelWidth && size[1] == first.pixelHeight && size[0] <= 800 && size[1] <= 600)
        #expect(first.active && first.sequence >= 1 && (first.viewportWidth ?? 0) > 0)
        #expect(try Self.tool("control_humanInput", click, cli: cli)["summary"] == "human clicked viewport")
        #expect(try Self.tool("control_humanInput", wheel, cli: cli)["summary"] == "human scrolled viewport")
        let frame: JSONValue = ["session": "default", "action": "frame"]
        let later = try Self.tool("page_screencast", frame, cli: cli).decode(ScreencastResult.self)
        #expect(later.active && later.sequence > first.sequence && later.imageBase64 != first.imageBase64)
        let stop: JSONValue = ["session": "default", "action": "stop"]
        let stopped = try Self.tool("page_screencast", stop, cli: cli).decode(ScreencastResult.self)
        #expect(!stopped.active && stopped.sequence == 0 && stopped.imageBase64 == nil)
        #expect(try cli.run("handback", "--owner", "pixel-1").status == 0)
        // The click landed on the point it named, and the wheel moved the page.
        #expect(try cli.run("wait", "--fn", "window.scrollY > 0", "--timeout-ms", "10000").status == 0)
        #expect(try cli.run("eval", "document.title").stdout == "clicked 120,80\n")
        let events = try cli.run("events", "--kinds", "control.humanInput").stdout
        #expect(events.contains("human clicked viewport") && events.contains("human scrolled viewport"))
        #expect(!events.contains("imageBase64") && !events.contains("deltaY") && !events.contains("pixel-1"))
    }
}
