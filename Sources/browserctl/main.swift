import ABSystem
import AutomatedChromeCLI
import BrowserHub
import BrowserKit
import Foundation
import HubDaemon
import HubRemote

// browserctl: the BrowserHub `browser` tool and the automated Chrome commands from the command line.

let usage = """
usage: browserctl browser [--engine apple_events|extension|devtools|automated_chrome] [--browser B] <action> [arguments] [options]
       browserctl browser --backend chromium|webkit [--session S] [--profile P] [--presentation visible|offscreen] <action> …
       browserctl [--engine E] [--browser B] --batch   one JSON object of browser tool arguments per stdin line
       browserctl <command> [arguments] [options]      automated Chrome commands (list below)
       browserctl mcp                            MCP server over stdio with the browser tool
       browserctl status                         sessions holding or waiting for a browser engine
       browserctl daemon                         runs the daemon (started on demand; daemon status|stop inspect it)
       browserctl remote pair|serve|devices|revoke   a paired BrowserHubMobile phone takes over sessions (remote --help)
       browserctl --native-host                  the native messaging host that Chrome starts for the extension

browser engines
  apple_events (default)  the user's own browser: --browser chrome (default), safari, a Chromium name or a bundle ID.
                          Needs the browser's "Allow JavaScript from Apple Events" for page actions; tabs work without it.
                          click, fill and key are macOS mouse and key events, so the browser window must be uncovered.
  extension               the user's Chrome with the BrowserHub extension; --profile <id> picks one of several
                          connected Chrome profiles. scripts/install-extension.sh sets it up.
  devtools                a separate Chrome with the BrowserHub profile, on an owned loopback port
  automated_chrome        a headless Chrome per --session (default "default"), opened on first use; sites can tell
                          it is automated (navigator.webdriver, HeadlessChrome). quit closes the session. Legacy:
                          kept until the independent backends reach parity (docs/AGENT_BROWSER_PLAN.md).

independent backends (experimental; instead of --engine, no extension)
  chromium                the automated Chrome session of --session, launched only from a pinned Chromium
                          (BROWSERHUB_AUTOMATED_CHROME; docs/AGENT_SETUP.md), never an installed Chrome. Same queue
                          and control as automated_chrome and `browserctl tui --session S`. Sites can tell it is automated.
  webkit                  a WKWebView window in the daemon per --session. No network inspection or console.
  --presentation offscreen (default) or visible, --profile NAME or private; both fixed when a session opens. By
                          default a session uses its own persistent profile, bh-auto-<24 hex of SHA-256(session)>.
                          An offscreen session takes no agent input on webkit; control take shows its window to the
                          person and release hides it again. On chromium control take keeps the same headless page
                          (watch it with `browserctl tui --session S`); only control take --headed relaunches it.
  capabilities            what the backend implements in this build (not proof; see docs/CAPABILITY_LEDGER.md)
  control take|release|status [--owner NAME] [--force] [--headed]
                          a person takes or returns control (terminal only; MCP may only read status). While a person
                          controls a session, agent input and page reads are refused; writes that waited are refused
                          after a handoff. --force recovers a lease left by an owner that went away. take --headed
                          (chromium) relaunches a headless session with a window, keeping cookies and tabs; pages
                          load again, so unsent form text is lost.
  click/fill on a backend accept --ref from the page result; without it, your own latest page read of the session counts.
  BROWSERHUB_DEFAULT_BACKEND=chromium|webkit|required makes a launcher use a backend when neither is given
                          (the standalone launcher sets chromium; unset keeps apple_events for older callers).

browser actions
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

The automated Chrome commands (snapshot, click @eN, har, trace, record, dialog, download, request-human, tui, …)
drive a headless Chrome per --session that sites can tell is automated. Element numbers belong to
`browserctl browser page`; @eN refs belong to `browserctl snapshot`. A call that mixes them is refused with a hint.

Calls go through the BrowserHub daemon (started on demand, standalone builds exit 60 s after the last client), which owns the Chrome
and makes write actions of different sessions wait their turn. Results go to stdout, errors to stderr.

Exit codes
  browserctl browser …, --batch, --engine …    0 ok, 1 error (the browser tool's isError), 64 usage
  automated Chrome commands                   0 ok, 1 action failed, 2 usage, 3 timeout, 4 target not found,
                                              5 navigation, 6 policy blocked, 7 human required, 8 session,
                                              9 browser, 10 daemon, 130 interrupted
BROWSERHUB_HOME sets the folder of the profiles and state (default ~/Library/Application Support/BrowserHub).
"""

/// Keeps the real main thread in its run loop for the WebKit backend. dispatchMain() would end the main thread, and
/// WebKit initializes only on it. A timer keeps the run loop alive while nothing else is scheduled.
func runMainLoop() -> Never {
    precondition(Thread.isMainThread, "the daemon's main loop runs on the main thread")
    let keepAlive = Timer(timeInterval: 3600, repeats: true) { _ in }
    RunLoop.main.add(keepAlive, forMode: .default)
    while true { CFRunLoopRun() }
}

func fail(_ message: String, _ status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8)); exit(status)
}

/// Command-line words to tool arguments: positionals by action, `--name value` options, `--read` as a flag.
func toolArguments(_ words: [String]) -> [String: Any] {
    var args: [String: Any] = [:], rest: [String] = [], i = 0
    let integers: Set = ["element", "limit", "text_limit"], flags = commandLineFlags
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
        "control": ["op"],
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

// Chrome starts browserctl as the native messaging host of the BrowserHub extension, with the extension's origin.
if NativeMessaging.isHostLaunch(CommandLine.arguments) { runNativeHost() }
// `browserctl remote …`: the bridge to a paired phone. It is not a browser tool action or an automated Chrome command.
if CommandLine.arguments.dropFirst().first == "remote" { exit(await RemoteCLI.run(Array(CommandLine.arguments.dropFirst(2)))) }
let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
let bundled = Bundle.main.bundleIdentifier == "dev.browserhub.BrowserHub" && Bundle.main.bundleURL.pathExtension == "app"
if bundled && (CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst() == ["daemon"]) {
    let activity = DaemonActivity()
    Thread.detachNewThread { runHubDaemon(executable: executable, menu: activity) }
    activity.waitUntilReady()
    BrowserMenu.run(activity: activity, version: BuildIdentity.version)
}
var words: [String]
let route = CommandLineRoute.resolve(Array(CommandLine.arguments.dropFirst()))
switch route {
case .browser, .mcp, .status:
    // The automated Chrome commands and the daemon refuse these themselves.
    if let message = retiredEnvironmentError(ProcessInfo.processInfo.environment) { fail(message, 64) }
default: break
}
switch route {
case .help:
    let arguments = CommandLine.arguments.dropFirst()
    print(usage + "\n" + AutomatedChromeCLI.help)
    exit(arguments.isEmpty || arguments == ["browser"] ? 64 : 0)
case .daemon:
    // The daemon also hosts the automated Chrome engine (BH-7.3). Its main thread runs a plain run loop for the
    // WebKit backend, which starts AppKit there only when a WebKit session opens.
    Thread.detachNewThread { runHubDaemon(executable: executable) }
    runMainLoop()
case .status:
    let reply = DaemonClient(identity: SessionIdentity.detect(), executable: executable).status()
    let data = reply.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.prettyPrinted, .sortedKeys]) }
    print(data.map { String(decoding: $0, as: UTF8.self) } ?? "No BrowserHub daemon runs.")
    exit(0)
case .mcp:
    // Every MCP session is a client of one daemon, which owns the engines and the queue (migration plan P1).
    let client = DaemonClient(identity: SessionIdentity.detect(), executable: executable)
    if bundled { client.startSession() }
    // The same version as `browserctl --version`.
    runMCPServer(version: BuildIdentity.version, call: client.call)
    exit(0)
case let .usage(message, status):
    fail("error: " + message, status)
case let .automatedChrome(arguments):
    await AutomatedChromeCLI.run(arguments)
case let .browser(arguments):
    words = arguments
}
var engine = "apple_events"
var explicitEngine = false
if let at = words.firstIndex(of: "--engine") {
    guard at + 1 < words.count else { fail(usage, 64) }
    engine = words[at + 1]; words.removeSubrange(at...at + 1); explicitEngine = true
}
var backend: String?
if let at = words.firstIndex(of: "--backend") {
    guard at + 1 < words.count, !explicitEngine else { fail("Use either --backend or --engine.\n\n" + usage, 64) }
    backend = words[at + 1]; words.removeSubrange(at...at + 1)
}
/// Tool arguments of a command-line call or `--batch` line: see `commandLineArguments`.
func routed(_ args: [String: Any]) throws -> [String: Any] {
    try commandLineArguments(args, backendFlag: backend, engineFlag: explicitEngine ? engine : nil,
                             environment: ProcessInfo.processInfo.environment)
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
            do {
                args = try routed(args)
                if args["browser"] == nil, let batchBrowser { args["browser"] = batchBrowser }
                let r = unpack(client.call(args))
                reply = r.error ? ["error": r.text, "kind": r.kind ?? "browser"] : ["text": r.text]
                if let jpeg = r.jpeg { reply["jpeg"] = jpeg }
            } catch let error as BrowserError {
                reply = ["error": error.message, "kind": error.kind.rawValue]
            } catch {
                reply = ["error": "\(error)", "kind": "invalidRequest"]
            }
        } else {
            reply = ["error": "Each line is one JSON object of browser tool arguments.", "kind": "invalidRequest"]
        }
        let data = (try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        FileHandle.standardOutput.write(data + Data([0x0a]))
    }
    exit(0)
}

var args: [String: Any]
do { args = try routed(toolArguments(words)) } catch { fail("error: \(error)", 64) }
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
