import BrowserKit
import Foundation

// browserctl: runs the BrowserHub `browser` tool from the command line.

let usage = """
usage: browserctl --engine devtools <action> [arguments] [options]
       browserctl --engine devtools --batch      one JSON object of tool arguments per stdin line
       browserctl mcp                            MCP server over stdio with the browser tool
       browserctl status                         sessions holding or waiting for a browser engine

Actions (devtools: a separate Chrome with the BrowserHub profile, on an owned loopback port)
  tabs | open <url> | navigate <url> | select_tab <id> | close_tab <id> | back | forward | reload
  page [--text-limit N] [--tree full]       numbered elements and page text
  click <element> [--read]                  refuses a covered, hidden or detached element before input
  fill <element> <text> [--read]
  key <combination> [--read]                Enter, Tab, ArrowDown, shift+Tab, cmd+a
  wait [--selector S] [--seconds N]
  js <expression>
  screenshot --out <file.jpg>
  network [--filter F] [--limit N] | response_body <request_id> | console [--limit N] | cookies
  quit                                      closes the Chrome that BrowserHub started

Each run connects again, so network, console and page changes cover that run only; --batch keeps them.
Results go to stdout. Errors go to stderr with exit 1; usage errors exit 64.
BROWSERHUB_HOME sets the folder of the profile and state file (default ~/Library/Application Support/BrowserHub).
"""

func fail(_ message: String, _ status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8)); exit(status)
}

/// Command-line words to tool arguments: positionals by action, `--name value` options, `--read` as a flag.
func toolArguments(_ words: [String], engine: String) -> [String: Any] {
    var args: [String: Any] = ["engine": engine], rest: [String] = [], i = 0
    let integers: Set = ["element", "limit", "text_limit"], flags: Set = ["read"]
    while i < words.count {
        let w = words[i]
        if w.hasPrefix("--") {
            let name = String(w.dropFirst(2)).replacingOccurrences(of: "-", with: "_")
            if flags.contains(name) { args[name] = true; i += 1; continue }
            guard i + 1 < words.count else { fail("\(w) needs a value.\n\n\(usage)", 64) }
            let value = words[i + 1]
            if integers.contains(name) { guard let n = Int(value) else { fail("\(w) needs a number.", 64) }; args[name] = n }
            else if name == "seconds" { guard let n = Double(value) else { fail("\(w) needs a number.", 64) }; args[name] = n }
            else { args[name] = value }
            i += 2; continue
        }
        rest.append(w); i += 1
    }
    guard let action = rest.first else { fail(usage, 64) }
    args["action"] = action
    let positional: [String: [String]] = [
        "open": ["url"], "navigate": ["url"], "select_tab": ["tab"], "select": ["tab"], "close_tab": ["tab"],
        "click": ["element"], "fill": ["element", "text"], "key": ["key"], "js": ["code"], "response_body": ["request_id"],
    ]
    let names = positional[action] ?? []
    let values = Array(rest.dropFirst())
    guard values.count <= names.count else { fail("Too many arguments for \(action).\n\n\(usage)", 64) }
    for (name, value) in zip(names, values) {
        if integers.contains(name) { guard let n = Int(value) else { fail("\(name) needs a number.", 64) }; args[name] = n }
        else { args[name] = value }
    }
    return args
}

var words = Array(CommandLine.arguments.dropFirst())
let version = "0.2.0"
let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
// P1 prototype switch: BROWSERHUB_COORDINATION=daemon (default) or lock.
let lockMode = ProcessInfo.processInfo.environment["BROWSERHUB_COORDINATION"] == "lock"
if words == ["daemon"] { runBrowserDaemon() }
if words == ["status"] {
    let reply = DaemonClient(identity: SessionIdentity.detect(), executable: executable).status()
    let data = reply.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys]) }
    print(data.map { String(decoding: $0, as: UTF8.self) } ?? "No BrowserHub daemon runs.")
    exit(0)
}
if words == ["mcp"] {
    let identity = SessionIdentity.detect()
    if lockMode {
        let session = BrowserSession(identity: identity, tool: BrowserTool(), coordination: LockCoordination(home: .standard))
        runMCPServer(version: version, call: session.call)
    } else {
        let client = DaemonClient(identity: identity, executable: executable)
        runMCPServer(version: version, call: client.call)
    }
    exit(0)
}
if words.isEmpty || words.contains("--help") || words.contains("-h") { print(usage); exit(words.isEmpty ? 64 : 0) }
var engine = "apple_events"
if let at = words.firstIndex(of: "--engine") {
    guard at + 1 < words.count else { fail(usage, 64) }
    engine = words[at + 1]; words.removeSubrange(at...at + 1)
}
let tool = BrowserTool()

if words == ["--batch"] {
    // One reply line per request line: {"text": …, "jpeg"?: …} or {"error": …, "kind": …}.
    while let line = readLine() {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        var reply: [String: Any]
        if var args = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] {
            if args["engine"] == nil { args["engine"] = engine }
            do {
                let result = try tool.call(args)
                reply = ["text": result.text]
                if let jpeg = result.jpeg { reply["jpeg"] = jpeg }
            } catch let error as BrowserError { reply = ["error": error.message, "kind": error.kind.rawValue] }
            catch { reply = ["error": "\(error)", "kind": "browser"] }
        } else {
            reply = ["error": "Each line is one JSON object of browser tool arguments.", "kind": "invalidRequest"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        FileHandle.standardOutput.write(data + Data([0x0a]))
    }
    exit(0)
}

var args = toolArguments(words, engine: engine)
let out = args.removeValue(forKey: "out") as? String
if args.str("action") == "screenshot", out == nil { fail("screenshot needs --out <file.jpg>.", 64) }
do {
    let result = try tool.call(args)
    if let jpeg = result.jpeg, let out {
        guard let data = Data(base64Encoded: jpeg) else { fail("The screenshot was not a JPEG.", 1) }
        try data.write(to: URL(fileURLWithPath: out))
        print(result.text + " Saved to \(out).")
    } else {
        print(result.text)
    }
} catch let error as BrowserError {
    fail(error.message, error.kind == .invalidRequest ? 64 : 1)
} catch {
    fail("\(error)", 1)
}

private extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String? { self[key] as? String }
}
