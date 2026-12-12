import ABCore
import ABFixtureServer
import ABProtocol
import ABTUI
import Foundation
import NIOPosix
import TerminalDriver
import TerminalUI
import Testing

/// What a terminal shows after the bytes the TUI wrote: text at the cursor, cursor moves (`CSI H`), full
/// clears (`CSI 2J`); every other sequence is skipped. Bytes are taken as they come; a character or a
/// sequence cut by a read waits for the rest.
struct TerminalScreen {
    private var cells: [[Character]]
    private var row = 0
    private var column = 0
    private var pending: [UInt8] = []

    init(cols: Int = 120, rows: Int = 40) {
        cells = Array(repeating: Array(repeating: " ", count: cols), count: rows)
    }

    var text: String {
        cells.map { String($0) }.joined(separator: "\n")
    }

    mutating func feed(_ bytes: [UInt8]) {
        pending += bytes
        let cut = Self.completeUTF8Length(pending)
        let scalars = Array((String(bytes: pending[..<cut], encoding: .utf8) ?? "").unicodeScalars)
        var rest = Array(pending[cut...])
        var index = 0
        while index < scalars.count {
            guard scalars[index] == "\u{1B}" else {
                put(scalars[index])
                index += 1
                continue
            }
            guard let end = Self.sequenceEnd(scalars, from: index) else {
                rest = Array(String(String.UnicodeScalarView(scalars[index...])).utf8) + rest
                break
            }
            apply(scalars[index...end])
            index = end + 1
        }
        pending = rest
    }

    private mutating func put(_ scalar: Unicode.Scalar) {
        guard scalar.value >= 0x20 else { return }
        if row < cells.count, column < cells[row].count { cells[row][column] = Character(scalar) }
        column += 1
    }

    private mutating func apply(_ sequence: ArraySlice<Unicode.Scalar>) {
        guard sequence.count > 2, sequence[sequence.startIndex + 1] == "[", let final = sequence.last else { return }
        let parameters = String(String.UnicodeScalarView(sequence.dropFirst(2).dropLast()))
        let numbers = parameters.split(separator: ";").map { Int($0) }
        if final == "H" {
            row = (numbers.first.flatMap(\.self) ?? 1) - 1
            column = (numbers.dropFirst().first.flatMap(\.self) ?? 1) - 1
        } else if final == "J", parameters == "2" {
            cells = cells.map { Array(repeating: " ", count: $0.count) }
        }
    }

    /// The index of the last scalar of the escape sequence at `start`, or nil while it is incomplete.
    private static func sequenceEnd(_ scalars: [Unicode.Scalar], from start: Int) -> Int? {
        guard start + 1 < scalars.count else { return nil }
        switch scalars[start + 1] {
        case "[":
            return scalars[(start + 2)...].firstIndex { ("@"..."~").contains($0) }
        case "_", "]", "P":
            // A string up to ST (`ESC \`) or BEL, such as a Kitty image or a window title.
            var index = start + 2
            while index < scalars.count {
                if scalars[index] == "\u{07}" { return index }
                if scalars[index] == "\\", scalars[index - 1] == "\u{1B}" { return index }
                index += 1
            }
            return nil
        default:
            return start + 1
        }
    }

    /// The length of the longest prefix that ends on a whole UTF-8 character.
    private static func completeUTF8Length(_ bytes: [UInt8]) -> Int {
        var start = bytes.count
        while start > 0, start > bytes.count - 4, bytes[start - 1] & 0xC0 == 0x80 { start -= 1 }
        guard start > 0 else { return bytes.count }
        let lead = bytes[start - 1]
        let length = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
        return start - 1 + length <= bytes.count ? bytes.count : start - 1
    }
}

/// `froloth-browser tui` on a pseudo-terminal of 120 by 40 cells: what a person types and every byte that
/// comes back.
final class TUITerminal {
    /// How long one `waitFor` waits for the screen.
    static let waitLimit = Duration.seconds(45)

    let process = Process()
    private let pty: PtyPair
    private let cli: CLI
    private let started = ContinuousClock.now
    private(set) var output: [UInt8] = []
    private var screen = TerminalScreen()
    /// Values that a failure report replaces with `[secret]`: what the test types into password fields.
    var secrets: [String] = []

    init(cli: CLI, arguments: [String] = []) throws {
        self.cli = cli
        pty = try PtyPair(cols: 120, rows: 40)
        var environment = ProcessInfo.processInfo.environment.merging(cli.extraEnvironment) { _, extra in extra }
        environment["BROWSERHUB_HOME"] = cli.home
        let retired = AppPaths.retiredEnvironment.map(\.name)
        for name in retired + ["FROLOTH_BROWSER_SESSION", "BROWSERHUB_DAEMON_IDLE_SECONDS"] {
            environment[name] = nil
        }
        let terminal = FileHandle(fileDescriptor: pty.ttyFD, closeOnDealloc: false)
        process.executableURL = CLI.productsDirectory.appendingPathComponent("froloth-browser")
        process.arguments = ["tui"] + arguments
        process.environment = environment
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func type(_ text: String) throws { try pty.writePrimary(Array(text.utf8)) }

    /// A left click at a cell, as SGR-1006 mouse reports.
    func click(column: Int, row: Int) throws {
        try type("\u{1B}[<0;\(column + 1);\(row + 1)M\u{1B}[<0;\(column + 1);\(row + 1)m")
    }

    /// Reads until the screen shows `text`, or with nil until the process ended. Returns the screen.
    ///
    /// A wait that runs out writes a report (the wait, the time it took, whether the TUI still runs, the
    /// screen, and the end of the daemon log) to stderr and to a file, and throws with the report.
    @discardableResult
    func waitFor(_ text: String?) async throws -> String {
        let began = ContinuousClock.now
        let deadline = began + Self.waitLimit
        defer {
            let took = ContinuousClock.now - began
            if took > .seconds(10) {
                CLI.note("TUI wait for \(Self.label(text)) took \(took)")
            }
        }
        while true {
            let read = try pty.readPrimaryNonBlocking()
            if !read.isEmpty {
                output += read
                screen.feed(read)
            }
            let current = screen.text
            if text.map(current.contains) ?? !process.isRunning { return current }
            guard ContinuousClock.now < deadline else {
                throw ABError(.timeout, report(waitingFor: text, since: began))
            }
            if read.isEmpty {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    private static func label(_ text: String?) -> String {
        text.map { "\"\($0)\"" } ?? "its end"
    }

    private func report(waitingFor text: String?, since began: ContinuousClock.Instant) -> String {
        let now = ContinuousClock.now
        let state = process.isRunning ? "running" : "exited with \(process.terminationStatus)"
        var lines = [
            "the TUI never showed \(Self.label(text)) within \(Self.waitLimit) "
                + "(waited \(now - began), \(now - started) since the TUI started; the TUI is \(state); "
                + "\(output.count) bytes received)",
            "--- screen",
            screen.text,
            "--- daemon log (last 40 lines)",
            cli.daemonLogTail(lines: 40)
        ].joined(separator: "\n")
        for secret in secrets where !secret.isEmpty {
            lines = lines.replacingOccurrences(of: secret, with: "[secret]")
        }
        let path = CLI.writeDiagnostics(lines, named: "tui-wait")
        CLI.note("TUI wait failed: \(lines.prefix { $0 != "\n" }) (report: \(path ?? "not written"))")
        return lines
    }
}

/// `froloth-browser tui <url>` as a browser of its own, against a real Chrome: started cold, read in the
/// reader view, searched and followed by hint; and signed in through the pixel view drawn with half blocks.
@Suite(.serialized)
struct StandaloneTUIEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private static let secret = "correct-horse-battery-staple"

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aColdStartReadsSearchesAndFollowsALink() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        // No daemon and no session: the TUI starts both, opens the page and takes control.
        let tui = try TUITerminal(cli: cli, arguments: [server.url("/login")])
        defer { if tui.process.isRunning { tui.process.terminate() } }

        let opened = try await tui.waitFor("Reset it [e")
        #expect(opened.contains("[Reader]"))
        // A browser of the person's own has no agent: no lease banner, and the logs start hidden even at
        // 120 columns until `l` shows them.
        #expect(!opened.contains("HUMAN CONTROL: you drive this session"))
        #expect(opened.contains("┌─ Page (reader) "))
        #expect(opened.contains("Forgot your password? Reset it [e"))
        #expect(!opened.contains("┌─ Action log "))
        try tui.type("l")
        try await tui.waitFor("┌─ Action log ")
        try tui.type("/")
        try await tui.waitFor("find in page")
        try tui.type("reset\r")
        try await tui.waitFor("for \"reset\" · n next, N prev")
        try tui.type("f")
        let hinted = try await tui.waitFor("follow hint ▸")
        let line = try #require(hinted.split(separator: "\n").first { $0.contains("Forgot your password? Reset it") })
        // The code stands in place of the `[eN]` of the link it follows.
        let code = try #require(line.firstMatch(of: /Reset it \[([asdfghjkl]+)\]/)?.output.1)
        try tui.type(String(code))
        let followed = try await tui.waitFor("# Reset password")
        #expect(followed.contains("/reset"))
        try tui.type("q")
        try await tui.waitFor(nil)
        #expect(tui.process.terminationStatus == 0)
        // Quitting handed the session back to the agent, which finds the page the person left it on.
        #expect(try cli.run("wait", "--for", "human-done").stdout == "the agent already controls default\n")
        #expect(try cli.run("get", "title").stdout == "Reset password\n")
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aPersonSignsInThroughHalfBlocksAndTheSecretIsNeverEchoed() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        // A small viewport makes a cell a few CSS pixels, so a click at a field's middle lands inside it.
        #expect(try cli.run("open", server.url("/login")).status == 0)
        #expect(try cli.run("emulate", "viewport", "480", "360").status == 0)
        let fields = try Self.fieldCenters(cli)
        let tui = try TUITerminal(
            cli: cli, arguments: [server.url("/login"), "--mode", "pixel", "--graphics", "half-block"])
        defer { if tui.process.isRunning { tui.process.terminate() } }
        tui.secrets = [Self.secret]

        let drawn = try await tui.waitFor("▀")
        #expect(drawn.contains("[Pixel]") && drawn.contains("┌─ Page (pixel) "))
        let cells = try Self.cells(of: fields, cli: cli)
        try tui.click(column: cells[0].x, row: cells[0].y)
        try await tui.waitFor("human clicked viewport")
        try tui.type("i")
        try await tui.waitFor("PIXEL INSERT ▸ keys go straight to page [redacted]")
        try tui.type("agent@example.test")
        try tui.type("\u{1B}")
        try await tui.waitFor("left pixel insert mode")
        try tui.click(column: cells[1].x, row: cells[1].y)
        try tui.type("i")
        try await tui.waitFor("PIXEL INSERT")
        try tui.type(Self.secret)
        try tui.type("\r")
        let signedIn = try await tui.waitFor("/dashboard")
        // In insert mode q is a key of the page; Escape gives the keyboard back to the TUI first.
        try tui.type("\u{1B}")
        try await tui.waitFor("left pixel insert mode")
        try tui.type("q")
        try await tui.waitFor(nil)
        #expect(tui.process.terminationStatus == 0)
        let welcome = try cli.run("get", "text", "css=#welcome")
        #expect(
            welcome.stdout == "Welcome, agent@example.test\n",
            "stderr: \(welcome.stderr)\ndaemon log:\n\(cli.daemonLogTail(lines: 40))")
        let events = try cli.run("events").stdout
        #expect(events.contains("human typed 1 chars into the page [redacted]"), "events: \(events.suffix(2000))")
        let written = try #require(String(bytes: tui.output, encoding: .utf8))
        for surface in [written, events, signedIn] {
            #expect(!surface.contains("correct-horse") && !surface.contains("battery-staple"))
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func attachingWithTakeoverReadsThePageAndOpensAndClosesTabs() async throws {
        let server = try await FixtureServer.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        #expect(try cli.run("open", server.url("/login")).status == 0)
        // Attaching to a running session with --takeover and no --mode reads the page.
        let tui = try TUITerminal(cli: cli, arguments: ["--takeover"])
        defer { if tui.process.isRunning { tui.process.terminate() } }
        let attached = try await tui.waitFor("Reset it [e")
        #expect(attached.contains("[Reader]") && attached.contains("HUMAN CONTROL: you drive this session"))
        #expect(attached.contains("┌─ Action log "))

        try tui.type(":tab new\r")
        try await tui.waitFor("human opened a tab")
        try await tui.waitFor("[t2 ")
        try tui.type(":tab close\r")
        try await tui.waitFor("human closed the active tab")
        // The last tab stays: the daemon refuses, the status says why, and the TUI keeps running.
        try tui.type(":tab close\r")
        let refused = try await tui.waitFor("cannot close the last tab")
        #expect(refused.split(separator: "\n").first.map { !$0.contains("[t2 ") } == true)
        #expect(tui.process.isRunning)

        // Ctrl+L clears and paints the screen again; ? shows the help, and q closes it without quitting.
        let clears = Self.clears(in: tui.output)
        try tui.type("\u{0C}?")
        try await tui.waitFor("┌─ Help · j/k scroll · ? or Esc closes")
        #expect(Self.clears(in: tui.output) > clears)
        try tui.type("q")
        try await tui.waitFor("┌─ Page (reader) ")
        #expect(tui.process.isRunning)
        try tui.type("q")
        try await tui.waitFor(nil)
        #expect(tui.process.terminationStatus == 0)

        // An explicit --mode wins over the default of --takeover.
        let tree = try TUITerminal(cli: cli, arguments: ["--takeover", "--mode", "semantic"])
        defer { if tree.process.isRunning { tree.process.terminate() } }
        let shown = try await tree.waitFor("┌─ Page (semantic) ")
        #expect(shown.contains("[Semantic]"))
        try tree.type("q")
        try await tree.waitFor(nil)
        #expect(tree.process.terminationStatus == 0)
    }

    /// How many times the terminal was told to clear the whole screen.
    private static func clears(in output: [UInt8]) -> Int {
        let clear: [UInt8] = Array("\u{1B}[2J".utf8)
        guard output.count >= clear.count else { return 0 }
        return (0...(output.count - clear.count)).count { output[$0..<($0 + clear.count)].elementsEqual(clear) }
    }

    /// The middles of the email and password fields, in CSS pixels of the viewport.
    private static func fieldCenters(_ cli: CLI) throws -> [ABTUI.ViewportPoint] {
        let script = "['email', 'password'].map(n => { const r = document.querySelector(`[name=${n}]`)"
            + ".getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2].join(',') }).join(';')"
        let ran = try cli.run("eval", script)
        let points = ran.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ";").map { pair in
            pair.split(separator: ",").compactMap { Double($0) }
        }
        try #require(points.count == 2 && points.allSatisfy { $0.count == 2 }, "eval: \(ran.stdout) \(ran.stderr)")
        return points.map { ABTUI.ViewportPoint(x: $0[0], y: $0[1]) }
    }

    /// The cells that show `points`: the picture sits at the top left of the pixel pane, below the header,
    /// the address line and the banner, and inside the border.
    private static func cells(of points: [ABTUI.ViewportPoint], cli: CLI) throws -> [TerminalPoint] {
        let call: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "page_screencast", "arguments": ["session": "default", "action": "frame"]]
        ]
        let ran = try cli.run(["mcp"], standardInput: Data(try JSONCoding.encode(call) + [0x0A]))
        let reply = try JSONCoding.decode(JSONValue.self, from: Array(ran.stdout.utf8))
        let content = try #require(reply["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
        let frame = try JSONCoding.decode(ScreencastResult.self, from: Array(content.utf8))
        let width = try #require(frame.pixelWidth)
        let height = try #require(frame.pixelHeight)
        let viewport = try #require(frame.viewportWidth.flatMap { across in frame.viewportHeight.map { (across, $0) } })
        let size = PixelGeometry.fit(
            pixelSize: TerminalSize(width: width, height: height), in: TerminalSize(width: 118, height: 34))
        return points.map { point in
            TerminalPoint(
                x: 1 + Int(point.x * Double(size.width) / viewport.0),
                y: 4 + Int(point.y * Double(size.height) / viewport.1))
        }
    }
}
