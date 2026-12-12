import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import Testing

/// `hover`, `select`, `drag` and `scroll` through the real CLI, and the wider `control.humanInput`
/// through the MCP tool, against a real browser.
@Suite(.serialized)
struct AdvancedActionEndToEndTests {
    private static let logLines = "document.getElementById('log').textContent.trim().split('\\n').join('|')"
    private static let toppings =
        "Array.from(document.getElementById('toppings').selectedOptions).map((o) => o.value).join('+')"

    /// The value of a JavaScript expression as the CLI prints it, without the line end.
    private static func eval(_ expression: String, _ cli: CLI) throws -> String {
        let result = try cli.run("eval", expression)
        #expect(result.status == 0, "eval: \(result.stderr)")
        return result.stdout.trimmingCharacters(in: .newlines)
    }

    /// The centre of an element in viewport coordinates.
    private static func center(of id: String, _ cli: CLI) throws -> (x: Double, y: Double) {
        let script = "(() => { const r = document.getElementById('\(id)').getBoundingClientRect();"
            + " return [r.x + r.width / 2, r.y + r.height / 2].join(); })()"
        let parts = try eval(script, cli).split(separator: ",").compactMap { Double($0) }
        try #require(parts.count == 2, "no box for \(id)")
        return (parts[0], parts[1])
    }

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

    /// One human action of `pixel-1` in the default session; returns the tool's answer.
    private static func human(_ action: String, _ fields: [String: JSONValue], cli: CLI) throws -> JSONValue {
        var arguments = fields
        arguments["session"] = "default"
        arguments["owner"] = "pixel-1"
        arguments["action"] = .string(action)
        return try tool("control_humanInput", .object(arguments), cli: cli)
    }

    // MARK: - CLI

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func hoverAndSelectActOnTheirTargets() async throws {
        try await PointerPages.withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/pointer.html")).status == 0)
            let hovered = try cli.run("hover", "css=#menu")
            #expect(hovered.status == 0, "stderr: \(hovered.stderr)")
            #expect(hovered.stdout.hasPrefix("hovered gen="))
            #expect(try Self.eval(Self.logLines, cli) == "hover menu")
            // A ref from a snapshot works as well as a selector, and the answer can carry a snapshot.
            let color = try PointerPages.ref("combobox", "Color", in: try cli.run("snapshot").stdout)
            let byRef = try cli.run("hover", color, "--snapshot", "--json")
            #expect(try byRef.envelope().data?["snapshot"] != nil, "\(byRef.stdout) \(byRef.stderr)")

            let selected = try cli.run("select", color, "g")
            #expect(selected.status == 0, "stderr: \(selected.stderr)")
            #expect(selected.stdout.hasPrefix("selected gen="))
            #expect(try cli.run("get", "value", "css=#color").stdout == "g\n")
            #expect(try cli.run("select", "css=#color", "Sunny").status == 0)
            #expect(try cli.run("get", "value", "css=#color").stdout == "y\n")
            #expect(try cli.run("select", "css=#toppings", "ham", "Pea").status == 0)
            #expect(try Self.eval(Self.toppings, cli) == "ham+pea")
            #expect(try Self.eval(Self.logLines, cli).hasSuffix("input toppings ham+pea|change toppings ham+pea"))
            try Self.checkSelectRefusals(cli)
        }
    }

    private static func checkSelectRefusals(_ cli: CLI) throws {
        let refused: [([String], String)] = [
            (["css=#color", "b"], "the option for value 1 of 1 is disabled"),
            (["css=#color", "r", "g"], "the select element takes one option, but 2 values were given"),
            (["css=#color", "no-such-option"], "no option matches value 1 of 1"),
            (["css=#plain", "r"], "the target is not a select element")
        ]
        for (arguments, message) in refused {
            let result = try cli.run(["select"] + arguments + ["--timeout-ms", "3000", "--json"])
            #expect(result.status == ExitCode.actionFailed.rawValue, "\(message): \(result.stdout)")
            let error = try result.envelope().error
            #expect(error?.code == .actionFailed)
            #expect(error?.message == message)
        }
        // A selection without a value is a usage error before any daemon call.
        #expect(try cli.run("select", "css=#color").status != 0)
        #expect(try cli.run("get", "value", "css=#color").stdout == "y\n")
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func dragAndScrollMoveThePointerAndTheWheel() async throws {
        try await PointerPages.withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/pointer.html")).status == 0)
            let dragged = try cli.run("drag", "css=#knob", "css=#slot")
            #expect(dragged.status == 0, "stderr: \(dragged.stderr)")
            #expect(dragged.stdout.hasPrefix("dragged gen="))
            #expect(try Self.eval(Self.logLines, cli) == "knob 270")
            #expect(try cli.run("drag", "css=#item-a", "css=#item-c").status == 0)
            #expect(
                try Self.eval(Self.logLines, cli)
                    == "knob 270|dragstart item-a|drop item-a on item-c|dragend item-a")
            let order = "Array.from(document.getElementById('list').children).map((li) => li.id).join()"
            #expect(try Self.eval(order, cli) == "item-b,item-c,item-a")

            let scrolled = try cli.run("scroll")
            #expect(scrolled.status == 0, "stderr: \(scrolled.stderr)")
            #expect(scrolled.stdout.hasPrefix("scrolled gen="))
            #expect(try Self.eval("window.scrollY", cli) == "400")
            #expect(try cli.run("scroll", "--dy", "-150").status == 0)
            #expect(try Self.eval("window.scrollY", cli) == "250")
            #expect(try cli.run("scroll", "css=#scroller", "--dy", "300").status == 0)
            #expect(try Self.eval("document.getElementById('scroller').scrollTop", cli) == "300")
            // The page has scrolled, and a click still lands on its element.
            #expect(try cli.run("click", "css=#plain", "--timeout-ms", "5000").status == 0)
            #expect(try Self.eval("document.activeElement.id", cli) == "plain")
            try Self.checkScrollRefusalsAndEvents(cli)
        }
    }

    private static func checkScrollRefusalsAndEvents(_ cli: CLI) throws {
        let refused: [([String], String)] = [
            (["--x", "5"], "scroll needs both x and y, or neither"),
            (["css=#scroller", "--x", "1", "--y", "2"], "scroll takes a target or a point, not both")
        ]
        for (arguments, message) in refused {
            let result = try cli.run(["scroll"] + arguments + ["--json"])
            #expect(result.status == ExitCode.usage.rawValue, "\(message): \(result.stdout)")
            #expect(try result.envelope().error?.message == message)
        }
        let atPoint = try cli.run("scroll", "--x", "600", "--y", "300", "--dx", "0", "--dy", "-50", "--json")
        #expect(try atPoint.envelope().ok, "\(atPoint.stdout) \(atPoint.stderr)")
        // Each action is an event that names its method and nothing of what it carried.
        let events = try cli.run("events").stdout
        for method in ["page.drag", "page.scroll"] {
            #expect(events.contains(method), "no event for \(method)")
        }
        #expect(!events.contains("item-a") && !events.contains("#scroller"))
    }

    // MARK: - control.humanInput

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aPersonInControlMovesClicksDragsSelectsAndPastes() async throws {
        try await PointerPages.withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/pointer.html")).status == 0)
            // The tip moves everything below it when it shows, so it shows before any point is read.
            #expect(try Self.eval("document.getElementById('tip').hidden = false", cli) == "false")
            let menu = try Self.center(of: "menu", cli)
            let move: [String: JSONValue] = ["x": .number(menu.x), "y": .number(menu.y)]
            // The pointer belongs to the person who holds the lease.
            #expect(try Self.human("mouseMove", move, cli: cli)["code"] == "policy_blocked")
            let drags = try Self.dragArguments(cli)
            #expect(try cli.run("takeover", "--owner", "pixel-1").status == 0)

            #expect(try Self.human("mouseMove", move, cli: cli)["summary"] == "human moved pointer")
            var click = move
            click["button"] = "right"
            #expect(try Self.human("mouseClick", click, cli: cli)["summary"] == "human clicked viewport")
            click["button"] = "left"
            click["clickCount"] = 2
            #expect(try Self.human("mouseClick", click, cli: cli)["summary"] == "human clicked viewport")
            click["clickCount"] = 3
            #expect(try Self.human("mouseClick", click, cli: cli)["code"] == "invalid_arguments")

            let focused = try Self.human("click", ["target": "css=#plain"], cli: cli)
            #expect(focused["summary"] == "human clicked [selector]")
            let pasted = try Self.human("insertText", ["text": "héllo wörld"], cli: cli)
            #expect(pasted["summary"] == "human typed 11 chars into the page [redacted]")
            let chosen = try Self.human("select", ["target": "css=#color", "values": ["Sunny"]], cli: cli)
            #expect(chosen["summary"] == "human selected option in [selector] [redacted]")
            for drag in drags {
                #expect(try Self.human("mouseDrag", drag, cli: cli)["summary"] == "human dragged viewport")
            }
            #expect(try cli.run("handback", "--owner", "pixel-1").status == 0)
            try Self.checkWhatThePersonDid(cli)
        }
    }

    /// The slider drag and the list drag, read from the page before the person takes over.
    private static func dragArguments(_ cli: CLI) throws -> [[String: JSONValue]] {
        try [("knob", "slot"), ("item-a", "item-c")].map { from, onto in
            let start = try center(of: from, cli)
            let end = try center(of: onto, cli)
            return ["x": .number(start.x), "y": .number(start.y), "toX": .number(end.x), "toY": .number(end.y)]
        }
    }

    private static func checkWhatThePersonDid(_ cli: CLI) throws {
        let expected = [
            "hover menu", "contextmenu menu", "dblclick menu", "input color y", "change color y", "knob 270",
            "dragstart item-a", "drop item-a on item-c", "dragend item-a"
        ]
        let log = try eval(logLines, cli)
        #expect(log == expected.joined(separator: "|"))
        #expect(try cli.run("get", "value", "css=#plain").stdout == "héllo wörld\n")
        #expect(try cli.run("get", "value", "css=#color").stdout == "y\n")
        // The events hold the redacted lines and nothing a person typed, chose, or pointed at.
        let events = try cli.run("events", "--kinds", "control.humanInput").stdout
        for summary in [
            "human moved pointer", "human clicked viewport", "human dragged viewport",
            "human typed 11 chars into the page [redacted]", "human selected option in [selector] [redacted]"
        ] {
            #expect(events.contains(summary), "no event: \(summary)")
        }
        for hidden in ["héllo", "wörld", "Sunny", "pixel-1", "toX", "clickCount", "#color"] {
            #expect(!events.contains(hidden), "the events leaked \(hidden)")
        }
    }
}
