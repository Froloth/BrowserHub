import ABCore
import ABProtocol
import Synchronization
import Testing

@testable import ABMCP

/// Records tool calls and answers them with a fixed result or error.
final class RecordingBackend: MCPBackend {
    private let calls = Mutex<[(RPCMethod, JSONValue?)]>([])
    private let outcome: Result<JSONValue, ABError>

    init(_ outcome: Result<JSONValue, ABError> = .success(["ok": true])) {
        self.outcome = outcome
    }

    var methods: [RPCMethod] { calls.withLock { $0.map(\.0) } }
    var params: [JSONValue?] { calls.withLock { $0.map(\.1) } }

    func call(_ method: RPCMethod, params: JSONValue?) async throws(ABError) -> JSONValue {
        calls.withLock { $0.append((method, params)) }
        // A real backend suspends on the daemon socket; so does this one.
        await Task.yield()
        return try outcome.get()
    }
}

/// The JSON-RPC and MCP behavior of `MCPServer`, against a recording backend.
@Suite struct MCPServerTests {
    static func server(_ backend: RecordingBackend = RecordingBackend()) -> MCPServer {
        MCPServer(backend: backend, info: MCPServerInfo(version: "9.9.9"))
    }

    /// Sends one line and decodes the reply. Nil when the server stays silent.
    static func ask(_ server: MCPServer, _ line: String) async throws -> JSONValue? {
        guard let reply = await server.handle(line: Array(line.utf8)) else { return nil }
        #expect(!reply.contains(0x0A), "a reply must be one line")
        return try JSONCoding.decode(JSONValue.self, from: reply)
    }

    static func request(_ id: JSONValue, _ method: String, _ params: JSONValue? = nil) throws -> String {
        var object: [String: JSONValue] = ["jsonrpc": "2.0", "id": id, "method": .string(method)]
        object["params"] = params
        return String(validating: try JSONCoding.encode(JSONValue.object(object)), as: UTF8.self) ?? ""
    }

    /// The text of a `tools/call` result, decoded, and its `isError` flag.
    static func toolOutput(_ reply: JSONValue?) throws -> (JSONValue, Bool) {
        let result = try #require(reply?["result"])
        let text = try #require(result["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(result["content"]?.arrayValue?.first?["type"]?.stringValue == "text")
        return (try JSONCoding.decode(JSONValue.self, from: Array(text.utf8)), result["isError"]?.boolValue ?? false)
    }

    @Test(arguments: ["2024-11-05", "2025-03-26", "2025-06-18"])
    func initializeEchoesASupportedRevision(version: String) async throws {
        let params: JSONValue = [
            "protocolVersion": .string(version), "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]
        ]
        let reply = try await Self.ask(Self.server(), try Self.request(1, "initialize", params))
        #expect(reply?["id"] == 1)
        #expect(reply?["jsonrpc"] == "2.0")
        let result = try #require(reply?["result"])
        #expect(result["protocolVersion"]?.stringValue == version)
        #expect(result["capabilities"] == ["tools": [:]])
        #expect(result["serverInfo"] == ["name": "froloth-browser", "version": "9.9.9"])
    }

    @Test func initializeOffersTheNewestRevisionForAnUnknownOneAndNeedsAVersion() async throws {
        let request = try Self.request("x", "initialize", ["protocolVersion": "1999-01-01"])
        let unknown = try await Self.ask(Self.server(), request)
        #expect(unknown?["id"] == "x")
        #expect(unknown?["result"]?["protocolVersion"]?.stringValue == MCPServer.supportedProtocolVersions[0])
        let missing = try await Self.ask(Self.server(), try Self.request(2, "initialize", [:]))
        #expect(missing?["error"]?["code"] == -32_602)
    }

    @Test func notificationsAndClientRepliesGetNoAnswer() async throws {
        let server = Self.server()
        #expect(try await Self.ask(server, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(try await Self.ask(server, #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{}}"#) == nil)
        #expect(try await Self.ask(server, #"{"jsonrpc":"2.0","method":"no/such/notification"}"#) == nil)
        #expect(try await Self.ask(server, #"{"jsonrpc":"2.0","id":7,"result":{}}"#) == nil)
        let ping = try await Self.ask(server, try Self.request(3, "ping"))
        #expect(ping == ["jsonrpc": "2.0", "id": 3, "result": [:]])
    }

    @Test func malformedEnvelopesGetJSONRPCErrors() async throws {
        let server = Self.server()
        struct Case {
            var line: String
            var code: Int
            var id: JSONValue

            init(_ line: String, _ code: Int, _ id: JSONValue) {
                self.line = line
                self.code = code
                self.id = id
            }
        }
        let cases: [Case] = [
            Case("{not json", -32_700, .null),
            Case("[]", -32_600, .null),
            Case("42", -32_600, .null),
            Case(#"{"jsonrpc":"1.0","id":1,"method":"ping"}"#, -32_600, 1),
            Case(#"{"jsonrpc":"2.0","id":{"a":1},"method":"ping"}"#, -32_600, .null),
            Case(#"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#, -32_600, .null),
            Case(#"{"jsonrpc":"2.0","id":1}"#, -32_600, 1),
            Case(#"{"jsonrpc":"2.0","id":1,"method":5}"#, -32_600, 1),
            Case(#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#, -32_601, 1),
            Case(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":[1]}"#, -32_602, 1)
        ]
        for item in cases {
            let reply = try await Self.ask(server, item.line)
            #expect(reply?["error"]?["code"] == .number(Double(item.code)), "\(item.line)")
            #expect(reply?["id"] == item.id, "\(item.line)")
            #expect(reply?["error"]?["message"]?.stringValue?.isEmpty == false)
        }
    }

    @Test func batchesAnswerEveryRequestInOneLine() async throws {
        let line =
            #"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"x"},"#
            + #"{"jsonrpc":"2.0","id":2,"method":"nope"}]"#
        let reply = try await Self.ask(Self.server(), line)
        let items = try #require(reply?.arrayValue)
        #expect(items.count == 2)
        #expect(items.first?["result"] == .object([:]))
        #expect(items.last?["error"]?["code"] == -32_601)
        #expect(try await Self.ask(Self.server(), #"[{"jsonrpc":"2.0","method":"x"}]"#) == nil)
    }

    @Test func toolsCallRunsTheMappedCommand() async throws {
        let backend = RecordingBackend(.success(["navigated": true, "url": "https://example.com/"]))
        let params: JSONValue = ["name": "page_open", "arguments": ["session": "s1", "url": "https://example.com"]]
        let reply = try await Self.ask(Self.server(backend), try Self.request(5, "tools/call", params))
        let (output, isError) = try Self.toolOutput(reply)
        #expect(!isError)
        #expect(output == ["navigated": true, "url": "https://example.com/"])
        #expect(backend.methods == [.pageOpen])
        #expect(backend.params == [["session": "s1", "url": "https://example.com"]])

        let listRequest = try Self.request(6, "tools/call", ["name": "session_list"])
        let noArguments = try await Self.ask(Self.server(backend), listRequest)
        #expect(try Self.toolOutput(noArguments).1 == false)
        #expect(backend.methods.last == .sessionList)
        #expect(backend.params.last == .some(nil))
    }

    @Test func invalidArgumentsAreToolErrorsAndNeverReachTheDaemon() async throws {
        let backend = RecordingBackend()
        let cases: [(JSONValue, String)] = [
            (["url": "https://example.com"], "page.open requires the parameter session"),
            (["session": "s", "url": 5], "the parameter url of page.open must be a string"),
            (["session": "s", "url": "https://example.com", "bogus": true], "page.open has no parameter named bogus")
        ]
        for (arguments, message) in cases {
            let params: JSONValue = ["name": "page_open", "arguments": arguments]
            let (output, isError) = try Self.toolOutput(
                try await Self.ask(Self.server(backend), try Self.request(1, "tools/call", params)))
            #expect(isError)
            #expect(output["code"] == "invalid_arguments")
            #expect(output["message"]?.stringValue == message)
        }
        #expect(backend.methods.isEmpty)
    }

    @Test func daemonErrorsBecomeToolErrorsWithTheABErrorJSON() async throws {
        let failure = ABError(
            .sessionNotFound, "no session named s", hint: "run `froloth-browser session list`",
            details: ["session": "s"])
        let backend = RecordingBackend(.failure(failure))
        let params: JSONValue = ["name": "session_close", "arguments": ["session": "s"]]
        let (output, isError) = try Self.toolOutput(
            try await Self.ask(Self.server(backend), try Self.request(1, "tools/call", params)))
        #expect(isError)
        #expect(try output.decode(ABError.self) == failure)
    }

    @Test func unknownToolsAndBadArgumentShapesAreInvalidParams() async throws {
        let server = Self.server()
        let paramsCases: [JSONValue] = [
            ["name": "page.open"],
            ["name": "hello"],
            ["name": "events_subscribe", "arguments": ["session": "s"]],
            ["arguments": [:]],
            ["name": "session_list", "arguments": ["a", "b"]]
        ]
        for params in paramsCases {
            let reply = try await Self.ask(server, try Self.request(9, "tools/call", params))
            #expect(reply?["error"]?["code"] == -32_602, "\(params)")
            #expect(reply?["id"] == 9)
        }
    }
}
