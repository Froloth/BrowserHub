import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import Testing

/// Recording by `@eN` ref and replaying against a page that numbers its elements differently, through
/// the real CLI.
@Suite(.serialized)
struct ResilientReplayEndToEndTests {
    /// A recorded step that a replay refuses, and what the refusal says.
    private struct RefusalCase {
        var name: String
        var step: String
        var message: String

        init(_ name: String, _ step: String, _ message: String) {
            self.name = name
            self.step = step
            self.message = message
        }
    }

    /// The refs of the first visit of `/shift.html`, by what they name.
    private struct Refs {
        var add: String
        var item: String
        var menu: String
        var color: String
        var card: String
        var bin: String
        var finish: String

        init(snapshot: String) throws {
            add = try PointerPages.ref("button", "Add item", in: snapshot)
            item = try PointerPages.ref("textbox", "Item", in: snapshot)
            menu = try PointerPages.ref("button", "Menu", in: snapshot)
            color = try PointerPages.ref("combobox", "Color", in: snapshot)
            card = try PointerPages.ref("button", "Card", in: snapshot)
            bin = try PointerPages.ref("button", "Bin", in: snapshot)
            finish = try PointerPages.ref("link", "Finish", in: snapshot)
        }
    }

    /// What `Finish` reports after the recorded steps, on the given visit of the page.
    private static func outcome(visit: Int) -> String {
        "/done.html?visit=\(visit)&add=1&promo=0&hover=1&item=milk&color=g&drop=card&y=300"
    }

    private static func write(_ recording: ActionRecording, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(try JSONCoding.encode(recording)).write(to: url)
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aRecordingByRefReplaysOnAPageWhoseRefsMoved() async throws {
        try await PointerPages.withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            let path = cli.home + "/out/shift.json"
            let recording = try Self.record(cli, server: server, to: path)
            try Self.checkRecording(recording)

            // The second visit starts with three more buttons, so every recorded ref is another element.
            let replayed = try cli.run("replay", path, "--session", "replay1", "--json")
            #expect(replayed.status == 0, "\(replayed.stdout) \(replayed.stderr)")
            let data = try #require(try replayed.envelope().data)
            #expect(data["steps"] == 8)
            #expect(data["resolvedRefs"] == 7)
            let landed = try cli.run("get", "url", "--session", "replay1").stdout
            #expect(landed == server.url(Self.outcome(visit: 2)) + "\n")
            try Self.replayWithoutSelectors(recording, cli)
        }
    }

    /// Records one action of each kind, every target an `@eN` ref of the first visit.
    private static func record(_ cli: CLI, server: FixtureServer, to path: String) throws -> ActionRecording {
        #expect(try cli.run("session", "open").status == 0)
        #expect(try cli.run("record", "start").stdout == "recording default\n")
        #expect(try cli.run("open", server.url("/shift.html")).status == 0)
        let refs = try Refs(snapshot: try cli.run("snapshot").stdout)
        let steps: [[String]] = [
            ["click", refs.add], ["fill", refs.item, "milk"], ["hover", refs.menu], ["select", refs.color, "g"],
            ["drag", refs.card, refs.bin], ["scroll", "--dy", "300"], ["click", refs.finish]
        ]
        for step in steps {
            let result = try cli.run(step)
            #expect(result.status == 0, "\(step.joined(separator: " ")): \(result.stderr)")
        }
        #expect(try cli.run("get", "url").stdout == server.url(outcome(visit: 1)) + "\n")
        let stopped = try cli.run("record", "stop", "--path", path, "--json")
        #expect(stopped.status == 0, "stderr: \(stopped.stderr)")
        let result = try #require(try stopped.envelope().data).decode(RecordStopResult.self)
        #expect(result.steps == 8 && result.redactedSteps == 0)
        return try ActionRecording.decode(Array(try Data(contentsOf: URL(fileURLWithPath: path))))
    }

    /// Every ref was recorded with selectors that were read before its action ran.
    private static func checkRecording(_ recording: ActionRecording) throws {
        let steps = recording.steps
        #expect(
            steps.map(\.method) == [
                "page.open", "page.click", "page.fill", "page.hover", "page.select", "page.drag", "page.scroll",
                "page.click"
            ])
        try #require(steps.count == 8)
        for index in [1, 2, 3, 4, 5, 7] {
            guard case .elementRef = steps[index].target else {
                Issue.record("step \(index + 1) did not keep its ref")
                continue
            }
            #expect(steps[index].fallbackTargets?.isEmpty == false, "step \(index + 1) has no selectors")
        }
        #expect(steps[1].fallbackTargets?.first == .css(#"[data-testid="add"]"#))
        #expect(steps[2].fallbackTargets?.first == .css(#"input[name="item"]"#))
        // The field is not a password field, and that was known before the fill ran: the value is kept.
        #expect(steps[2].value == "milk" && !steps[2].isRedacted)
        #expect(steps[3].fallbackTargets?.first == .css("#menu"))
        #expect(steps[4].fallbackTargets?.first == .css("#color") && steps[4].values == ["g"])
        #expect(steps[5].fallbackTargets?.first == .css(#"[data-testid="card"]"#))
        #expect(steps[5].destinationFallbacks?.first == .css(#"[data-testid="bin"]"#))
        #expect(steps[6].target == nil && steps[6].deltaY == 300 && steps[6].fallbackTargets == nil)
        // This click left the page. Its selectors could only be read before it ran.
        #expect(steps[7].fallbackTargets?.first == .css(#"[data-testid="finish"]"#))
    }

    /// The control: the same refs without usable selectors name whatever has those numbers now.
    private static func replayWithoutSelectors(_ recording: ActionRecording, _ cli: CLI) throws {
        let open = recording.steps[0]
        var bare = recording.steps[1]
        bare.fallbackTargets = nil
        var gone = bare
        gone.fallbackTargets = [.css("#no-such-element")]
        // Of two selectors the one that names a single element wins over the one that names many.
        var ambiguous = bare
        ambiguous.fallbackTargets = [.css("button"), .css(#"[data-testid="add"]"#)]
        // A selector that names many elements is still better than a ref: its first match is used.
        var many = bare
        many.fallbackTargets = [.css("button")]
        let path = cli.home + "/out/handmade.json"
        try write(ActionRecording(steps: [open, bare, gone, ambiguous, many]), to: path)

        let replayed = try cli.run("replay", path, "--session", "replay2", "--json")
        #expect(replayed.status == 0, "\(replayed.stdout) \(replayed.stderr)")
        #expect(try replayed.envelope().data?["resolvedRefs"] == 2)
        // The bare ref and the ref whose selector is gone clicked a button that was not there when the
        // steps were recorded, and so did the first of the many buttons.
        let summary = try cli.run("eval", "--main-world", "summary()", "--session", "replay2").stdout
        #expect(summary == "visit=3&add=1&promo=3&hover=0&item=&color=r&drop=none&y=0\n")
    }

    /// Every step is checked before the first one runs, so no browser is needed to see a replay refused.
    @Test func replayRefusesPointerStepsItCannotRun() throws {
        let cli = CLI(browser: .fake)
        defer { cli.cleanUp() }
        let noTarget = "step 1 of the recording has no target"
        let refusals = [
            RefusalCase("hover", #"{"method":"page.hover"}"#, noTarget),
            RefusalCase("select", #"{"method":"page.select","target":"css=#c"}"#, "has no values"),
            RefusalCase(
                "empty", #"{"method":"page.select","target":"css=#c","values":[]}"#,
                "select needs at least one value"),
            RefusalCase("drag", #"{"method":"page.drag","target":"@e1"}"#, "has no destination"),
            RefusalCase("source", #"{"method":"page.drag","destination":"@e1"}"#, noTarget),
            RefusalCase(
                "both", #"{"method":"page.scroll","target":"@e1","x":1,"y":2}"#,
                "scroll takes a target or a point, not both"),
            RefusalCase("half", #"{"method":"page.scroll","x":1}"#, "scroll needs both x and y, or neither"),
            RefusalCase(
                "fallback", #"{"method":"page.hover","target":"@e1","fallbackTargets":["bare"]}"#,
                "not a valid action")
        ]
        for refusal in refusals {
            let url = URL(fileURLWithPath: cli.home + "/recordings/\(refusal.name).json")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"version":1,"steps":[\#(refusal.step)]}"#.utf8).write(to: url)
            let result = try cli.run("replay", url.path, "--json")
            #expect(result.status == ExitCode.usage.rawValue, "\(refusal.name): \(result.stdout) \(result.stderr)")
            let error = try result.envelope().error
            #expect(error?.code == .invalidArguments, "\(refusal.name)")
            #expect(error?.message.contains(refusal.message) == true, "\(refusal.name): \(error?.message ?? "")")
        }
        // Nothing ran, so no daemon was started.
        #expect(try cli.run("daemon", "status").stdout == "not running\n")
    }
}
