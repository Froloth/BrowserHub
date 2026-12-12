import ABCDP
import ABChromium
import ABCore
import Testing

/// What a tab sends to the browser, checked without a browser: a scripted transport records every CDP
/// command. Pages can detect `Runtime.enable` and anything run in their main world, so the default path
/// must send neither.
@Suite struct CDPFootprintTests {
    /// Commands that leave a trace a page can observe.
    private static let detectableMethods: Set<String> = [
        "Runtime.enable", "Page.addScriptToEvaluateOnNewDocument", "Runtime.addBinding"
    ]
    private static let isolatedContextID = 7

    private static func respond(_ command: CDPCommand) -> [JSONValue] {
        let result: JSONValue =
            switch command.method {
            case "Target.attachToTarget":
                ["sessionId": "S1"]
            case "Page.getFrameTree":
                ["frameTree": ["frame": ["id": "F1", "loaderId": "L1", "url": "https://example.test/"]]]
            case "Page.createIsolatedWorld":
                ["executionContextId": .number(Double(isolatedContextID))]
            case "Runtime.evaluate":
                ["result": ["type": "string", "value": "complete"]]
            default:
                [:]
            }
        return [["id": .number(Double(command.id)), "result": result]]
    }

    private static func page() async -> (BrowserPage, ScriptedTransport) {
        let transport = ScriptedTransport(responder: respond)
        let connection = CDPConnection(transport: transport)
        await connection.start()
        return (BrowserPage(tabID: .first, targetID: "T1", connection: connection, process: nil), transport)
    }

    @Test func attachingAndEvaluatingSendNothingAPageCanDetect() async throws {
        let (page, transport) = await Self.page()
        let outcome = try await page.eval(expression: "document.title")
        #expect(outcome.world == .isolated)

        let sent = transport.sentCommands
        #expect(sent.contains { $0.method == "Target.attachToTarget" })
        #expect(sent.allSatisfy { !Self.detectableMethods.contains($0.method) })
        let evaluations = sent.filter { $0.method == "Runtime.evaluate" }
        #expect(!evaluations.isEmpty)
        for evaluation in evaluations {
            #expect(evaluation.params?["contextId"]?.intValue == Self.isolatedContextID)
        }
    }

    @Test func mainWorldEvaluationIsExplicitAndReported() async throws {
        let (page, transport) = await Self.page()
        let outcome = try await page.eval(expression: "window.appState", world: .main)
        #expect(outcome.world == .main)
        let evaluation = transport.sentCommands.first { command in
            command.method == "Runtime.evaluate" && command.params?["expression"]?.stringValue == "window.appState"
        }
        #expect(evaluation != nil)
        #expect(evaluation?.params?["contextId"] == nil)
        #expect(!transport.sentCommands.contains { $0.method == "Runtime.enable" })
    }

    @Test func consoleCaptureSendsRuntimeEnableOnlyWhileOn() async throws {
        let (page, transport) = await Self.page()
        _ = try await page.eval(expression: "1")
        #expect(!transport.sentCommands.contains { $0.method == "Runtime.enable" })
        #expect(try await page.setConsoleCapture(true))
        #expect(try await !page.setConsoleCapture(true))
        #expect(await page.isCapturingConsole)
        #expect(transport.sentCommands.filter { $0.method == "Runtime.enable" }.map(\.sessionId) == ["S1"])

        #expect(try await page.setConsoleCapture(false))
        #expect(transport.sentCommands.last { $0.method.hasPrefix("Runtime.") }?.method == "Runtime.disable")
        #expect(await !page.isCapturingConsole)
    }

    @Test func captureTurnedOnBeforeAttachingIsSentWhenTheTabAttaches() async throws {
        let (page, transport) = await Self.page()
        #expect(try await page.setConsoleCapture(true))
        #expect(transport.sentCommands.isEmpty)
        _ = try await page.eval(expression: "1")
        #expect(transport.sentCommands.filter { $0.method == "Runtime.enable" }.map(\.sessionId) == ["S1"])
    }
}
