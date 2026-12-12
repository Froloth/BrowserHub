#!/bin/zsh
# Builds a baseline browser tool from mac-pilot 6965390 (mac-cu 2.3.0) Browser.swift and Support.swift, unchanged except
# for one line, with the app-session stubs that mac-pilot's browser-safety-selfcheck uses. It speaks the same JSON lines
# as `browserctl --batch`. The installed mac-cu 2.3.0 cannot be measured on macOS 27: URLSession reports the debugger
# WebSocket request as http://, so its `originalRequest?.url == endpoint` check fails and every devtools call answers
# "Not connected to the devtools Chrome." The patch compares host, port and path instead, as BrowserKit does.
# Differences from the installed tool: no accessibility "Window:" line, no approval prompt, devtools profile in a temporary
# folder. BASELINE_ENGINE=apple_events runs the original apple_events engine on the browser named by each request's
# "browser" (a running app's bundle ID); its AppleScript runs on the main thread, as in mac-cu. A request may name its
# own "engine". For the extension engine (BH-4) the same binary is the native host of the mac-cu extension: Chrome
# starts it with the extension's origin, and its sockets are in $BASELINE_HOME/chrome-sockets.
# The output goes to a temporary folder and is never committed.
# Usage: scripts/build-mac-cu-baseline.sh <mac-pilot checkout> <output folder>
set -eu
repo=$1 out=$2
src=mac-computer-use/skills/mac-computer-use/scripts/mac-cu-src
mkdir -p "$out"
git -C "$repo" show 6965390:$src/Browser.swift > "$out/Browser.swift"
git -C "$repo" show 6965390:$src/Support.swift > "$out/Support.swift"
old='guard pid != nil, let endpoint, let socket, socket.originalRequest?.url == endpoint else'
new='guard pid != nil, let endpoint, let socket, let sent = socket.originalRequest?.url, sent.host == endpoint.host, sent.port == endpoint.port, sent.path == endpoint.path else'
grep -qF "$old" "$out/Browser.swift"
python3 - "$out/Browser.swift" "$old" "$new" <<'EOF'
import sys
p, old, new = sys.argv[1:]
s = open(p).read(); assert s.count(old) == 1; open(p, 'w').write(s.replace(old, new))
EOF
cat > "$out/Baseline.swift" <<'EOF'
import AppKit
struct ToolError: Error { let message: String; init(_ message: String) { self.message = message } }
let supportFolder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BASELINE_HOME"]!)
struct Session { let app: NSRunningApplication; var name: String { app.localizedName ?? "baseline" }; let activityID = UUID() }
let currentSession: Session? = Session(app: NSRunningApplication.current)
var sessions: [pid_t: Session] = [:]
/// The engine of the request being handled; the extension engine asks for Chrome's session only for its pid.
var requestEngine = "devtools"
func session(for name: String) throws -> Session {
    // The baseline's own process, so an extension request never picks the user's running Chrome.
    if requestEngine == "extension", name == "com.google.Chrome" { return Session(app: NSRunningApplication.current) }
    // runningApplications can miss an app in a process without a main run loop; fall back to the executable's pid.
    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: name).first { return Session(app: app) }
    if let exe = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name).flatMap({ Bundle(url: $0)?.executableURL?.lastPathComponent }),
       let pid = Int32(shell("/usr/bin/pgrep", ["-x", exe], timeout: 5).output.split(separator: "\n").first ?? ""),
       let app = NSRunningApplication(processIdentifier: pid) { return Session(app: app) }
    throw ToolError("baseline: \(name) is not running")
}
func frontWindow(of session: Session) -> AXUIElement? { nil }
func capture(session: Session, window: AXUIElement) -> String? { nil }
func string(_ el: AXUIElement, _ name: String) -> String? { nil }
func approve(_ name: String, bundleID: String?) throws {}
func frontmostPID() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
func shell(_ path: String, _ args: [String], timeout: Double) -> (status: Int32, output: String) {
    let p = Process(), pipe = Pipe(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}
func jpegBase64(_ image: CGImage, size: CGSize) throws -> String { throw ToolError("baseline: no image") }
func noScreenshot(_ message: String) -> String { message }
struct DecisionServiceError: Error { let message: String }
struct DecideAnswer { let line: String, sure: Bool }
func decideQuestions(_ value: Any?) throws -> [String: Any] { [:] }
func windowState(source: String, intro: String, slim: Bool, tree: () throws -> String, picture: () throws -> String?,
                 text: String?) throws -> (state: String, zone: String, lossy: Bool) { throw ToolError("baseline: no decide") }
func askDecide(questions: [String: Any], state: String, zone: String, lossy: Bool, model: String?) throws -> [DecideAnswer] { throw ToolError("baseline: no decide") }

@main struct Baseline {
    static func main() {
        // Chrome starts the baseline as the native host of the mac-cu extension (com.kakao.mac_cu), as mac-cu does.
        if CommandLine.arguments.dropFirst().first?.hasPrefix("chrome-extension://") == true { runNativeHost() }
        let engine = ProcessInfo.processInfo.environment["BASELINE_ENGINE"] ?? "devtools"
        Thread.detachNewThread {
            while let line = readLine() {
                var reply: [String: Any]
                do {
                    var args = parseJSONDict(Data(line.utf8)) ?? [:]; if args["engine"] == nil { args["engine"] = engine }
                    requestEngine = args["engine"] as? String ?? engine
                    let r = try browserTool(args)
                    reply = ["text": ((r["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()]
                } catch let e as ToolError { reply = ["error": e.message] } catch { reply = ["error": "\(error)"] }
                FileHandle.standardOutput.write(encodeJSON(reply)! + Data([0x0a]))
            }
            exit(0)
        }
        dispatchMain()
    }
}
EOF
swiftc -O -parse-as-library "$out/Browser.swift" "$out/Support.swift" "$out/Baseline.swift" -o "$out/mac-cu-baseline"
print "$out/mac-cu-baseline"
