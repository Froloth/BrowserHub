// The `browser` MCP tool. Schema of mac-pilot main (mac-cu 3.0.0) main.swift, which is mac-cu 2.3.0 without `verify`
// (migration plan Q1); see THIRD_PARTY_NOTICES.md.
import Foundation

private func p(_ t: String, _ d: String? = nil, e: [String]? = nil) -> [String: Any] {
    var o: [String: Any] = ["type": t]; if let d { o["description"] = d }; if let e { o["enum"] = e }; return o
}
private func s(_ d: String? = nil, e: [String]? = nil) -> [String: Any] { p("string", d, e: e) }

public let browserActions = ["tabs", "open", "navigate", "select_tab", "close_tab", "back", "forward", "reload", "page", "click", "fill",
                             "key", "wait", "js", "screenshot", "network", "response_body", "console", "cookies", "quit"]
public let browserEngines = ["apple_events", "extension", "devtools", "automated_chrome"]

/// The `browser` tool definition for tools/list.
public let browserToolDefinition: [String: Any] = [
    "name": "browser",
    "description": "Browser DOM/JS: tabs → page → click/fill by number. apple_events: user's Chrome/Safari (browser), real macOS input only in the window page read. extension: signed-in Chrome. devtools: own Chrome; pages see navigator.webdriver. automated_chrome: headless per session; sites see navigator.webdriver and HeadlessChrome. No traces in the page.",
    "inputSchema": [
        "type": "object",
        "properties": [
            "action": s(e: browserActions),
            "engine": s(e: browserEngines), "url": s(), "text": s(), "browser": s(),
            "tab": s(), "element": p("integer"), "key": s(), "code": s(), "selector": s(),
            "seconds": p("number", "wait: 10s, max 30."), "text_limit": p("integer", "page: 4000 chars default"),
            "filter": s("network URL substring"), "limit": p("integer"),
            "request_id": s("network ID"),
            "read": p("boolean", "click/fill/key/navigate/select_tab: include page delta."),
            "tree": ["type": "string", "enum": ["delta", "full"], "default": "delta", "description": "full forces complete tree/page."],
            "wait": p("number", "Seconds to wait if another session holds this browser engine, default 15."),
            "session": s("automated_chrome session, default \"default\"; opened on first use."),
        ] as [String: Any],
        "required": ["action"],
    ] as [String: Any],
]

public let serverInstructions = "browser: tabs → page → click/fill by element number. Engines: apple_events (user's Chrome/Safari; default), extension (user's Chrome via its extension), devtools (own Chrome), automated_chrome (headless; sites can tell it is automated). Writes wait while another session uses it; if coordination.waiting names a session behind you, finish promptly. Hand CAPTCHAs and human checks to the user."

/// One agent session's use of the `browser` tool: coordination around write actions, and the MCP result.
public final class BrowserSession {
    public let identity: SessionIdentity
    private let tool: BrowserTool
    private let coordination: BrowserCoordination
    private let engineLock: NSLock

    /// `engineLock` serializes engine calls of sessions that share one `DevToolsEngines` in a process.
    public init(identity: SessionIdentity, tool: BrowserTool, coordination: BrowserCoordination, engineLock: NSLock = NSLock()) {
        (self.identity, self.tool, self.coordination, self.engineLock) = (identity, tool, coordination, engineLock)
    }

    /// Runs one tools/call of `browser` and returns its MCP result.
    public func call(_ args: [String: Any]) -> [String: Any] {
        let action = args.str("action") == "select" ? "select_tab" : args.str("action") ?? ""
        let engineName = (args.str("engine") ?? "apple_events").lowercased()
        // A hosted engine names its own resource (one per automated Chrome session) and serializes its own calls.
        let hosted = tool.hostedEngine(engineName)
        let resource = hosted?.resource(args) ?? "browser:" + engineName
        var held = false, waited = 0.0
        var result: [String: Any]
        do {
            if !browserReadActions.contains(action) && browserActions.contains(action) {
                let seconds = min(max(args.dbl("wait") ?? 15, 0), 120)
                waited = try coordination.acquire(resource, by: identity, purpose: action, seconds: seconds)
                held = true
            }
            let r = try hosted == nil ? engineLock.withLock { try tool.call(args) } : tool.call(args)
            var content: [[String: Any]] = [["type": "text", "text": r.text]]
            if let jpeg = r.jpeg { content.append(["type": "image", "data": jpeg, "mimeType": "image/jpeg"]) }
            result = ["content": content]
        } catch let error as BrowserError {
            result = ["content": [["type": "text", "text": error.message]], "isError": true, "structuredContent": errorInfo(error)]
        } catch {
            result = ["content": [["type": "text", "text": "\(error)"]], "isError": true, "structuredContent": ["effect": "refused"]]
        }
        var info = result["structuredContent"] as? [String: Any] ?? [:], notes: [String] = []
        let waiting = coordination.waiting(behind: identity.session)
        if held { coordination.release(resource, by: identity.session) }
        var coord: [String: Any] = [:]
        if !waiting.isEmpty {
            coord["waiting"] = waiting.map { ["resource": $0.resource, "position": $0.position, "session": $0.waiter.session,
                                              "label": $0.waiter.label, "agent": $0.waiter.agent, "project": $0.waiter.project, "pid": Int($0.waiter.pid)] }
            for r in Set(waiting.map(\.resource)).sorted() {
                notes.append("Coordination: \(waiting.filter { $0.resource == r }.map(\.waiter.label).joined(separator: ", ")) waiting for \(resourceLabel(r)).")
            }
        }
        if waited >= 0.05 { coord["waited_seconds"] = (waited * 100).rounded() / 100 }
        guard !coord.isEmpty else { return result }
        info["coordination"] = coord
        result["structuredContent"] = info
        if !notes.isEmpty, var content = result["content"] as? [[String: Any]], let text = content.first?["text"] as? String {
            content[0]["text"] = text + "\n\n" + notes.joined(separator: " ")
            result["content"] = content
        }
        return result
    }
}

/// The reply to one MCP JSON-RPC request, or nil for a notification.
public func mcpReply(_ req: [String: Any], version: String, call: ([String: Any]) -> [String: Any]) -> [String: Any]? {
    guard let method = req.str("method"), let id = req["id"] else { return nil }
    let params = req.dict("params") ?? [:]
    var out: [String: Any] = ["jsonrpc": "2.0", "id": id]
    switch method {
    case "initialize":
        out["result"] = ["protocolVersion": params.str("protocolVersion") ?? "2025-06-18", "capabilities": ["tools": [String: Any]()],
                         "serverInfo": ["name": "browserhub", "version": version], "instructions": serverInstructions]
    case "tools/list": out["result"] = ["tools": [browserToolDefinition]]
    case "tools/call":
        if params.str("name") == "browser" { out["result"] = call(params.dict("arguments") ?? [:]) }
        else { out["result"] = ["content": [["type": "text", "text": "Unknown tool \(params.str("name") ?? "")."]], "isError": true] }
    case "ping": out["result"] = [String: Any]()
    default: out["error"] = ["code": -32601, "message": "Method not found: \(method)"]
    }
    return out
}

/// MCP JSON-RPC over newline-delimited stdio. `call` runs tools/call of `browser`.
public func runMCPServer(version: String, call: @escaping ([String: Any]) -> [String: Any]) {
    while let line = readLine(strippingNewline: true) {
        let reply: [String: Any]?
        if let req = parseJSONDict(Data(line.utf8)) { reply = mcpReply(req, version: version, call: call) }
        else { reply = ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]] }
        guard let reply, let data = try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes]) else { continue }
        FileHandle.standardOutput.write(data + Data([0x0a]))
    }
}

/// The structured part of an error answer: refused, or partial (mac-cu's effect values) when the action stopped after
/// some of its input went out, with that input.
func errorInfo(_ error: BrowserError) -> [String: Any] {
    var info: [String: Any] = ["effect": error.sent.isEmpty ? "refused" : "partial", "kind": error.kind.rawValue]
    if !error.sent.isEmpty { info["sent"] = error.sent }
    return info
}
