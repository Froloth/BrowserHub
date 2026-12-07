import ABCore
import ABProtocol
import Synchronization
import Testing

@testable import ABMCP

/// Collects reply lines.
final class CollectingOutput: MCPOutput {
    private let lines = Mutex<[[UInt8]]>([])

    var replies: [JSONValue] {
        lines.withLock { $0 }.compactMap { try? JSONCoding.decode(JSONValue.self, from: $0) }
    }

    func send(_ line: [UInt8]) async {
        lines.withLock { $0.append(line) }
        await Task.yield()
    }
}

/// `tools/list` mirrors `CommandCatalog`, and the stdio framing cuts lines however input arrives.
@Suite struct MCPToolsAndStdioTests {
    @Test func everyCatalogCommandButHelloAndSubscribeIsATool() async throws {
        let reply = try await MCPServerTests.ask(MCPServerTests.server(), try MCPServerTests.request(1, "tools/list"))
        let tools = try #require(reply?["result"]?["tools"]?.arrayValue)
        let names = tools.compactMap { $0["name"]?.stringValue }
        let expected = RPCMethod.allCases.filter { $0 != .hello && $0 != .eventsSubscribe }
        #expect(names == expected.map(MCPToolCatalog.toolName))
        #expect(names.count == CommandCatalog.all.count - 2)
        #expect(Set(names).count == names.count)
        for name in names {
            #expect(name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }, "\(name)")
            let method = try #require(MCPToolCatalog.method(forTool: name))
            #expect(MCPToolCatalog.toolName(for: method) == name)
        }
        #expect(MCPToolCatalog.method(forTool: "hello") == nil)
        #expect(MCPToolCatalog.method(forTool: "events_subscribe") == nil)
        #expect(MCPToolCatalog.toolName(for: .emulateUserAgent) == "emulate_ua")
    }

    @Test func schemasFollowTheDescriptors() throws {
        for (tool, descriptor) in zip(MCPToolCatalog.tools(), MCPToolCatalog.descriptors) {
            #expect(tool["description"]?.stringValue == descriptor.summary)
            #expect(tool["annotations"]?["readOnlyHint"]?.boolValue == !descriptor.isMutating)
            let schema = try #require(tool["inputSchema"])
            #expect(schema["type"] == "object")
            #expect(schema["additionalProperties"] == false)
            let required = schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            #expect(required == descriptor.parameters.filter(\.isRequired).map(\.name))
            for parameter in descriptor.parameters {
                let property = try #require(schema["properties"]?[parameter.name])
                #expect(property["description"]?.stringValue == parameter.summary)
            }
        }
        let open = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .sessionOpen))
        let allowDomains = open["inputSchema"]?["properties"]?["allowDomains"]
        #expect(allowDomains?["type"] == "array")
        #expect(allowDomains?["items"] == ["type": "string"])
        #expect(open["inputSchema"]?["properties"]?["headless"]?["type"] == "boolean")
        let snapshot = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .pageSnapshot))
        #expect(snapshot["inputSchema"]?["properties"]?["depth"]?["type"] == "integer")
        #expect(snapshot["annotations"]?["readOnlyHint"] == true)
        let status = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .daemonStatus))
        #expect(status["inputSchema"]?["required"] == nil)
    }

    @Test func serveFramesLinesAcrossChunksAndAnswersEachRequest() async {
        let backend = RecordingBackend()
        let server = MCPServer(backend: backend, info: MCPServerInfo(version: "1"))
        let output = CollectingOutput()
        let text =
            #"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\r\n\n   \n"
            + #"{"jsonrpc":"2.0","method":"notifications/initialized"}"# + "\n"
            + #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"session_list"}}"# + "\n"
            + #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#
        let bytes = Array(text.utf8)
        let (input, feed) = AsyncStream<[UInt8]>.makeStream()
        // Chunks of 7 bytes split every line somewhere.
        for start in stride(from: 0, to: bytes.count, by: 7) {
            feed.yield(Array(bytes[start..<min(start + 7, bytes.count)]))
        }
        feed.finish()
        await MCPStdio.serve(server, input: input, output: output)
        let replies = output.replies
        #expect(replies.count == 3)
        #expect(Set(replies.compactMap { $0["id"]?.intValue }) == [1, 2, 3])
        #expect(backend.methods == [.sessionList])
    }

    @Test func anOverlongLineIsAParseErrorAndEndsTheSession() async {
        let server = MCPServer(backend: RecordingBackend(), info: MCPServerInfo(version: "1"))
        let output = CollectingOutput()
        let (input, feed) = AsyncStream<[UInt8]>.makeStream()
        let chunk = [UInt8](repeating: 0x20, count: 1024 * 1024)
        for _ in 0...(MCPStdio.maxLineLength / chunk.count) {
            feed.yield(chunk)
        }
        feed.yield(Array(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8) + [0x0A])
        feed.finish()
        await MCPStdio.serve(server, input: input, output: output)
        #expect(output.replies.map { $0["error"]?["code"] } == [-32_700])
    }

    @Test func daemonBackendShapesMatchTheCLIWhenNoDaemonRuns() {
        #expect(DaemonBackend.shape(nil, of: .daemonStatus) == ["running": false])
        #expect(DaemonBackend.shape(["pid": 1], of: .daemonStatus) == ["running": true, "daemon": ["pid": 1]])
        #expect(DaemonBackend.shape(nil, of: .daemonStop) == ["stopped": false])
        #expect(DaemonBackend.shape(["ok": true], of: .daemonStop) == ["stopped": true])
        #expect(DaemonBackend.shape(nil, of: .sessionList) == ["sessions": []])
        #expect(DaemonBackend.shape(["x": 1], of: .pageOpen) == ["x": 1])
        #expect(DaemonBackend.methodsWithoutAutoStart == [.daemonStatus, .daemonStop, .sessionList])
    }
}
