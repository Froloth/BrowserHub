import BrowserKit
import Foundation
import HubDaemon

// browserctl: runs the BrowserHub `browser` tool from the command line.

let usage = """
usage: browserctl [--engine apple_events|devtools|automated_chrome] [--browser B] <action> [arguments] [options]
       browserctl [--engine E] [--browser B] --batch   one JSON object of tool arguments per stdin line
       browserctl mcp                            MCP server over stdio with the browser tool
       browserctl status                         sessions holding or waiting for a browser engine

Engines
  apple_events (default)  the user's own browser: --browser chrome (default), safari, a Chromium name or a bundle ID.
                          Needs the browser's "Allow JavaScript from Apple Events" for page actions; tabs work without it.
                          click, fill and key are macOS mouse and key events, so the browser window must be uncovered.
  devtools                a separate Chrome with the BrowserHub profile, on an owned loopback port
  automated_chrome        a headless Chrome per --session (default "default"), opened on first use; sites can tell
                          it is automated (navigator.webdriver, HeadlessChrome). quit closes the session.

Actions
  tabs | open <url> | navigate <url> | select_tab <id> | close_tab <id> | back | forward | reload
  page [--text-limit N] [--tree full]       numbered elements and page text
  click <element> [--read]                  refuses a covered, hidden or detached element before input
  fill <element> <text> [--read]
  key <combination> [--read]                after page: Enter, Tab, ArrowDown, shift+Tab, cmd+a
  wait [--selector S] [--seconds N]
  js <expression>
  screenshot --out <file.jpg>
  network [--filter F] [--limit N] | response_body <request_id> | console [--limit N] | cookies
  quit                                      closes the Chrome that BrowserHub started (devtools, automated_chrome)

Calls go through the BrowserHub daemon (started on demand, exits 60 s after its last client), which owns the Chrome
and makes write actions of different sessions wait their turn. network covers requests since the daemon attached.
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
// The daemon also hosts the automated Chrome engine of `froloth-browser` (BH-7.3).
if words == ["daemon"] { runHubDaemon(executable: executable) }
if words == ["status"] {
    let reply = DaemonClient(identity: SessionIdentity.detect(), executable: executable).status()
    let data = reply.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys]) }
    print(data.map { String(decoding: $0, as: UTF8.self) } ?? "No BrowserHub daemon runs.")
    exit(0)
}
if words == ["mcp"] {
    // Every MCP session is a client of one daemon, which owns the engines and the queue (migration plan P1).
    let client = DaemonClient(identity: SessionIdentity.detect(), executable: executable)
    runMCPServer(version: version, call: client.call)
    exit(0)
}
if words.isEmpty || words.contains("--help") || words.contains("-h") { print(usage); exit(words.isEmpty ? 64 : 0) }
var engine = "apple_events"
if let at = words.firstIndex(of: "--engine") {
    guard at + 1 < words.count else { fail(usage, 64) }
    engine = words[at + 1]; words.removeSubrange(at...at + 1)
}
var batchBrowser: String?
// Command-line calls go through the daemon too, so they wait for MCP sessions and keep the engine state between runs.
let client = DaemonClient(identity: SessionIdentity.detect(), executable: executable)

/// The text, image, error and error kind of an MCP tool result.
func unpack(_ result: [String: Any]) -> (text: String, jpeg: String?, error: Bool, kind: String?) {
    let content = result["content"] as? [[String: Any]] ?? []
    let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    let jpeg = content.first { $0["type"] as? String == "image" }?["data"] as? String
    return (text, jpeg, result["isError"] as? Bool == true, (result["structuredContent"] as? [String: Any])?["kind"] as? String)
}

if words.first == "--browser", words.count == 3, words[2] == "--batch" { batchBrowser = words[1]; words = ["--batch"] }
if words == ["--batch"] {
    // One reply line per request line: {"text": …, "jpeg"?: …} or {"error": …, "kind": …}.
    while let line = readLine() {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        var reply: [String: Any]
        if var args = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] {
            if args["engine"] == nil { args["engine"] = engine }
            if args["browser"] == nil, let batchBrowser { args["browser"] = batchBrowser }
            let r = unpack(client.call(args))
            reply = r.error ? ["error": r.text, "kind": r.kind ?? "browser"] : ["text": r.text]
            if let jpeg = r.jpeg { reply["jpeg"] = jpeg }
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
let result = unpack(client.call(args))
if result.error { fail(result.text, result.kind == BrowserError.Kind.invalidRequest.rawValue ? 64 : 1) }
if let jpeg = result.jpeg, let out {
    guard let data = Data(base64Encoded: jpeg), (try? data.write(to: URL(fileURLWithPath: out))) != nil else { fail("Could not save the screenshot to \(out).", 1) }
    print(result.text + " Saved to \(out).")
} else {
    print(result.text)
}

private extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String? { self[key] as? String }
}
