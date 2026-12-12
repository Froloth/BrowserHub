public import ABCore
public import ABProtocol

/// Runs one daemon command for a tool call.
public protocol MCPBackend: Sendable {
    func call(_ method: RPCMethod, params: JSONValue?) async throws(ABError) -> JSONValue
}

/// How the server names itself in `initialize`.
public struct MCPServerInfo: Sendable, Equatable {
    public var name: String
    public var version: String

    public init(name: String = "froloth-browser", version: String) {
        self.name = name
        self.version = version
    }
}

/// A JSON-RPC 2.0 error object.
struct JSONRPCError: Error, Equatable {
    var code: Int
    var message: String

    static let parseError = Self(code: -32_700, message: "Parse error")

    static func invalidRequest(_ detail: String) -> Self {
        Self(code: -32_600, message: "Invalid Request: \(detail)")
    }

    static func methodNotFound(_ method: String) -> Self {
        Self(code: -32_601, message: "Method not found: \(method.prefix(128))")
    }

    static func invalidParams(_ detail: String) -> Self {
        Self(code: -32_602, message: "Invalid params: \(detail)")
    }
}

/// The Model Context Protocol server: answers JSON-RPC 2.0 messages with the catalog's tools.
///
/// It keeps no state between messages, so requests may be handled concurrently. Transport lives in
/// `MCPStdio`; this type only maps one message to at most one reply.
public struct MCPServer: Sendable {
    /// Revisions this server speaks, newest first. A client asking for another revision gets the newest.
    public static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let backend: any MCPBackend
    private let info: MCPServerInfo

    public init(backend: any MCPBackend, info: MCPServerInfo) {
        self.backend = backend
        self.info = info
    }

    /// Answers one line of input. Returns the reply line without its newline, or nil for notifications
    /// and for replies from the client.
    public func handle(line: [UInt8]) async -> [UInt8]? {
        guard let message = try? JSONCoding.decode(JSONValue.self, from: line) else {
            return Self.encode(Self.errorReply(id: .null, .parseError))
        }
        guard case .array(let batch) = message else {
            return await handle(message: message).map(Self.encode)
        }
        guard !batch.isEmpty else {
            return Self.encode(Self.errorReply(id: .null, .invalidRequest("empty batch")))
        }
        var replies: [JSONValue] = []
        for item in batch {
            if let reply = await handle(message: item) {
                replies.append(reply)
            }
        }
        return replies.isEmpty ? nil : Self.encode(.array(replies))
    }

    /// Answers one JSON-RPC message.
    func handle(message: JSONValue) async -> JSONValue? {
        guard case .object(let object) = message else {
            return Self.errorReply(id: .null, .invalidRequest("a message must be an object"))
        }
        let id = object["id"]
        if let id, id.stringValue == nil, id.intValue == nil {
            return Self.errorReply(id: .null, .invalidRequest("id must be a string or an integer"))
        }
        guard object["jsonrpc"]?.stringValue == "2.0" else {
            return Self.errorReply(id: id ?? .null, .invalidRequest("jsonrpc must be \"2.0\""))
        }
        guard let methodValue = object["method"] else {
            // A reply to a request this server never sends: nothing to answer.
            if object["result"] != nil || object["error"] != nil { return nil }
            return Self.errorReply(id: id ?? .null, .invalidRequest("method is missing"))
        }
        guard let method = methodValue.stringValue else {
            return Self.errorReply(id: id ?? .null, .invalidRequest("method must be a string"))
        }
        // Notifications (`notifications/initialized`, `notifications/cancelled`, ...) never get a reply.
        guard let id else { return nil }
        do {
            return ["jsonrpc": "2.0", "id": id, "result": try await dispatch(method, params: object["params"])]
        } catch {
            return Self.errorReply(id: id, error)
        }
    }

    private func dispatch(_ method: String, params: JSONValue?) async throws(JSONRPCError) -> JSONValue {
        let arguments = try Self.paramsObject(params)
        switch method {
        case "initialize":
            return try initialize(arguments)
        case "ping":
            return [:]
        case "tools/list":
            return ["tools": .array(MCPToolCatalog.tools())]
        case "tools/call":
            return try await callTool(arguments)
        default:
            throw .methodNotFound(method)
        }
    }

    private func initialize(_ params: [String: JSONValue]) throws(JSONRPCError) -> JSONValue {
        guard let requested = params["protocolVersion"]?.stringValue else {
            throw .invalidParams("initialize requires protocolVersion")
        }
        let version = Self.supportedProtocolVersions.contains(requested) ? requested : Self.supportedProtocolVersions[0]
        return [
            "protocolVersion": .string(version),
            "capabilities": ["tools": [:]],
            "serverInfo": ["name": .string(info.name), "version": .string(info.version)],
            "instructions": """
                Each tool runs one froloth-browser command. Name a session in every call: session_open starts \
                its browser, page_snapshot lists element refs (@eN) that page_click and page_fill accept. \
                Sites can tell the browser session_open starts is automated (navigator.webdriver; headless \
                Chrome names itself in its user agent); nothing hides that. Scripts run in an isolated world \
                unless world is main, and console capture is off until console_capture turns it on.
                """
        ]
    }

    private func callTool(_ params: [String: JSONValue]) async throws(JSONRPCError) -> JSONValue {
        guard let name = params["name"]?.stringValue else {
            throw .invalidParams("tools/call requires a tool name")
        }
        guard let method = MCPToolCatalog.method(forTool: name) else {
            throw .invalidParams("unknown tool \(name.prefix(128))")
        }
        let arguments = params["arguments"]
        switch arguments {
        case nil, .null, .object:
            break
        default:
            throw .invalidParams("tool arguments must be an object")
        }
        do {
            try CommandCatalog.validate(arguments, for: method)
            let result = try await backend.call(method, params: arguments == .null ? nil : arguments)
            return Self.toolResult(result, isError: false)
        } catch {
            return Self.toolResult((try? JSONValue(encoding: error)) ?? .string(error.message), isError: true)
        }
    }

    private static func paramsObject(_ params: JSONValue?) throws(JSONRPCError) -> [String: JSONValue] {
        switch params {
        case nil, .null: return [:]
        case .object(let object): return object
        default: throw .invalidParams("params must be an object")
        }
    }

    /// A `tools/call` result: the JSON value as one text block.
    static func toolResult(_ value: JSONValue, isError: Bool) -> JSONValue {
        let text = (try? JSONCoding.encode(value)).flatMap { String(validating: $0, as: UTF8.self) } ?? "null"
        return ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }

    static func errorReply(id: JSONValue, _ error: JSONRPCError) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(error.code)), "message": .string(error.message)]]
    }

    static func encode(_ value: JSONValue) -> [UInt8] {
        // A tree of `JSONValue` always encodes; the fallback keeps the one-line contract if it ever does not.
        (try? JSONCoding.encode(value)) ?? Array(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"#.utf8)
            + Array(#""message":"Internal error"}}"#.utf8)
    }
}
