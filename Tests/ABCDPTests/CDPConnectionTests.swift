import ABCDP
import ABCore
import Foundation
import Testing

@Suite struct CDPCodecTests {
    @Test func commandBytesAreStable() throws {
        let bytes = try CDPCodec.encode(
            CDPCommand(id: 3, method: "Page.navigate", params: ["url": "about:blank"], sessionId: "S1"))
        #expect(
            String(bytes: bytes, encoding: .utf8)
                == #"{"id":3,"method":"Page.navigate","params":{"url":"about:blank"},"sessionId":"S1"}"#)
    }

    @Test func decodesResponsesAndEvents() throws {
        #expect(
            try CDPCodec.decode(Array(#"{"id":1,"result":{"product":"Chrome/1"}}"#.utf8))
                == .response(id: 1, result: .success(["product": "Chrome/1"])))
        #expect(
            try CDPCodec.decode(Array(#"{"id":2,"error":{"code":-32601,"message":"no such method"}}"#.utf8))
                == .response(id: 2, result: .failure(.remote(code: -32601, message: "no such method"))))
        #expect(
            try CDPCodec.decode(Array(#"{"method":"Target.attachedToTarget","params":{"a":1},"sessionId":"S"}"#.utf8))
                == .event(CDPEvent(method: "Target.attachedToTarget", params: ["a": 1], sessionId: "S")))
    }

    @Test(arguments: ["", "[]", "{}", #"{"params":{}}"#])
    func rejectsMalformedMessages(text: String) {
        #expect(throws: CDPError.self) { try CDPCodec.decode(Array(text.utf8)) }
    }
}

@Suite struct CDPConnectionTests {
    /// Answers every command with `{"echo": <method>}`.
    private static func echo(_ command: CDPCommand) -> [JSONValue] {
        [["id": .number(Double(command.id)), "result": ["echo": .string(command.method)]]]
    }

    @Test func correlatesResponsesWithCommands() async throws {
        let transport = ScriptedTransport(responder: Self.echo)
        let connection = CDPConnection(transport: transport)
        await connection.start()

        async let first = connection.send("Browser.getVersion")
        async let second = connection.send("Target.getTargets", params: ["filter": []], sessionID: "S1")
        #expect(try await first == ["echo": "Browser.getVersion"])
        #expect(try await second == ["echo": "Target.getTargets"])

        let sent = transport.sentCommands
        #expect(Set(sent.map(\.id)).count == 2)
        #expect(sent.first { $0.method == "Target.getTargets" }?.sessionId == "S1")
        await connection.close()
    }

    @Test func answersArrivingOutOfOrderReachTheRightCaller() async throws {
        let transport = ScriptedTransport()
        let connection = CDPConnection(transport: transport)
        await connection.start()

        async let slow = connection.send("slow")
        async let fast = connection.send("fast")
        let commands = try await Self.waitForCommands(2, on: transport)
        let slowID = try #require(commands.first { $0.method == "slow" }?.id)
        let fastID = try #require(commands.first { $0.method == "fast" }?.id)
        transport.deliver(["id": .number(Double(fastID)), "result": ["who": "fast"]])
        transport.deliver(["id": .number(Double(slowID)), "result": ["who": "slow"]])

        #expect(try await fast == ["who": "fast"])
        #expect(try await slow == ["who": "slow"])
        await connection.close()
    }

    @Test func remoteErrorsAreThrown() async throws {
        let transport = ScriptedTransport { command in
            [["id": .number(Double(command.id)), "error": ["code": -32000, "message": "boom"]]]
        }
        let connection = CDPConnection(transport: transport)
        await connection.start()
        await #expect(throws: CDPError.remote(code: -32000, message: "boom")) {
            try await connection.send("Page.navigate")
        }
        await connection.close()
    }

    @Test func pendingCommandsFailWhenTheBrowserGoesAway() async throws {
        let transport = ScriptedTransport()
        let connection = CDPConnection(transport: transport)
        await connection.start()

        let pending = Task { try await connection.send("never.answered") }
        _ = try await Self.waitForCommands(1, on: transport)
        transport.finish()
        await #expect(throws: CDPError.connectionClosed) { try await pending.value }
        await #expect(throws: CDPError.connectionClosed) { try await connection.send("after.close") }
    }

    @Test func cancellingTheCallerAbandonsTheCommand() async throws {
        let transport = ScriptedTransport()
        let connection = CDPConnection(transport: transport)
        await connection.start()

        let task = Task { try await connection.send("never.answered") }
        _ = try await Self.waitForCommands(1, on: transport)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await connection.close()
    }

    @Test func eventsReachEverySubscriberAndMalformedFramesAreCounted() async throws {
        let transport = ScriptedTransport(responder: Self.echo)
        let connection = CDPConnection(transport: transport)
        let first = await connection.events()
        let second = await connection.events()
        await connection.start()

        transport.deliver(rawFrame: Array("not json".utf8))
        transport.deliver(["method": "Page.loadEventFired", "params": ["timestamp": 1], "sessionId": "S1"])
        // A round trip after the deliveries guarantees the connection has processed them.
        _ = try await connection.send("sync")

        let expected = CDPEvent(method: "Page.loadEventFired", params: ["timestamp": 1], sessionId: "S1")
        var firstIterator = first.makeAsyncIterator()
        var secondIterator = second.makeAsyncIterator()
        #expect(await firstIterator.next() == expected)
        #expect(await secondIterator.next() == expected)
        #expect(await connection.malformedFrameCount == 1)

        await connection.close()
        #expect(await firstIterator.next() == nil)
    }

    private static func waitForCommands(_ count: Int, on transport: ScriptedTransport) async throws -> [CDPCommand] {
        try await withDeadline(.seconds(10), clock: ContinuousClock(), what: "commands to be written") {
            while transport.sentCommands.count < count {
                await Task.yield()
            }
            return transport.sentCommands
        }
    }
}
