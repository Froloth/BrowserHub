// The devtools engine: a separate Chrome that BrowserHub starts with its own profile and an owned loopback port.
// Moved from mac-pilot 6965390 mac-cu-src/Browser.swift (see THIRD_PARTY_NOTICES.md). BrowserHub adds a state file so
// that a later browserctl process can find the Chrome an earlier one started, after checking it is still that Chrome.
import AppKit
import Darwin
import Foundation

/// Where BrowserHub keeps its files: `BROWSERHUB_HOME`, or ~/Library/Application Support/BrowserHub.
public struct BrowserHome: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    public static var standard: BrowserHome {
        if let path = ProcessInfo.processInfo.environment["BROWSERHUB_HOME"], !path.isEmpty { return BrowserHome(folder: URL(fileURLWithPath: path)) }
        return BrowserHome(folder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BrowserHub"))
    }
    /// The Chrome profile of the devtools engine. It is never the user's Chrome profile.
    public var devToolsProfile: URL { folder.appendingPathComponent("devtools-profile") }
    var devToolsState: URL { folder.appendingPathComponent("devtools-chrome.json") }
}

/// Accepts only the debugger WebSocket of the loopback listener on `port`.
public func ownedDebuggerURL(_ address: String, port: Int) throws -> URL {
    guard (1...65535).contains(port), let parts = URLComponents(string: address),
          parts.scheme == "ws", ["127.0.0.1", "localhost", "[::1]"].contains(parts.percentEncodedHost?.lowercased()),
          parts.port == port, parts.user == nil, parts.password == nil, parts.fragment == nil, let url = parts.url
    else { throw BrowserError(.refused, "Refused a debugger WebSocket outside the owned loopback endpoint.") }
    return url
}

let missingTab = "The selected Chrome tab is unavailable. Use tabs, open, or select_tab."
/// The page with `targetID` among the devtools Chrome's pages, or `.missingTab`.
public func selectedDevToolsPage(_ targetID: String?, in pages: [[String: Any]]) throws -> [String: Any] {
    guard let targetID, let page = pages.first(where: { $0.str("targetId") == targetID }) else { throw BrowserError(.missingTab, missingTab) }
    return page
}

/// Start time of a process, which tells a reused pid from the original one.
private func startIdentity(_ pid: pid_t) -> [UInt64]? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_start_tvsec > 0 else { return nil }
    return [info.pbi_start_tvsec, info.pbi_start_tvusec]
}
private func executablePath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
}

private final class LocalDebuggerSession: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// What the state file records about the running devtools Chrome.
private struct ChromeState: Codable {
    var pid: Int32, start: [UInt64], executable: String, port: Int, path: String, target: String?, world: IsolatedWorld?
}

/// The Chrome of the devtools engine and its debugger connection.
final class DevToolsChrome: CDPTransport {
    let appName = "Google Chrome"
    private let home: BrowserHome
    private var process: Process?
    private var state: ChromeState?
    private var socket: URLSessionWebSocketTask?, endpoint: URL?
    private(set) var targetID: String?
    /// BrowserHub's isolated world in the selected tab. Saved so that the next browserctl run finds the same numbers.
    var world: IsolatedWorld? { didSet { save() } }
    private(set) var didQuit = false
    private let transport: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: LocalDebuggerSession(), delegateQueue: nil)
    }()
    private let lock = NSLock()
    private var sessionID: String?
    private var nextID = 0, waiters: [Int: DispatchSemaphore] = [:], replies: [Int: [String: Any]] = [:]
    private var requestOrder: [String] = [], requestRows: [String: [String: Any]] = [:]

    private init(home: BrowserHome) { self.home = home }
    deinit { transport.invalidateAndCancel() }

    /// The pid while it still names the Chrome this object started or adopted.
    var pid: pid_t? {
        guard let state else { return nil }
        if let process, !process.isRunning { return nil }
        return startIdentity(state.pid) == state.start ? state.pid : nil
    }
    var isAttached: Bool { lock.withLock { sessionID != nil } }

    // MARK: Start, adopt, stop

    /// Starts Chrome with the BrowserHub profile and connects to its debugger.
    static func launch(home: BrowserHome, selectInitialTab: Bool) throws -> DevToolsChrome {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome"),
              let exe = Bundle(url: app)?.executableURL else { throw BrowserError(.unsupported, "Google Chrome is not installed.") }
        let chrome = DevToolsChrome(home: home), profile = home.devToolsProfile
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.removeItem(at: home.devToolsState)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let process = Process()
        process.executableURL = exe
        process.arguments = ["--remote-debugging-port=0", "--remote-debugging-address=127.0.0.1",
                             "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "about:blank"]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        chrome.process = process
        let pid = process.processIdentifier
        do {
            guard let start = startIdentity(pid) else { throw BrowserError(.browser, "The launched Chrome exited at once.") }
            for _ in 0..<60 {
                guard process.isRunning, startIdentity(pid) == start else {
                    throw BrowserError(.browser, "The launched Chrome exited or changed identity. Its devtools profile may already be in use.")
                }
                if let (port, path) = activePort(profile), listens(pid: pid, port: port) {
                    chrome.state = ChromeState(pid: pid, start: start, executable: exe.resolvingSymlinksInPath().path, port: port, path: path, target: nil, world: nil)
                    try chrome.connect()
                    if selectInitialTab, let page = try chrome.pages().first, let id = page.str("targetId") { try chrome.attach(id) }
                    chrome.save()
                    if let front, front != pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                        NSRunningApplication(processIdentifier: front)?.activate()
                    }
                    return chrome
                }
                usleep(250_000)
            }
            throw BrowserError(.browser, "The launched Chrome did not publish an owned devtools listener in \(profile.path).")
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }
    }

    /// The devtools Chrome a previous BrowserHub process started, if the state file still names it: the same pid and
    /// start time, the same executable, and its own loopback listener on the recorded port.
    static func adopt(home: BrowserHome, attachSelected: Bool) throws -> DevToolsChrome? {
        guard let data = try? Data(contentsOf: home.devToolsState), let state = try? JSONDecoder().decode(ChromeState.self, from: data),
              startIdentity(state.pid) == state.start, executablePath(state.pid).map({ URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) == state.executable,
              let (port, path) = activePort(home.devToolsProfile), port == state.port, path == state.path,
              listens(pid: state.pid, port: port)
        else { return nil }
        let chrome = DevToolsChrome(home: home)
        chrome.state = state
        try chrome.connect()
        chrome.targetID = state.target
        if attachSelected, let target = state.target, (try? selectedDevToolsPage(target, in: chrome.pages())) != nil {
            try chrome.attach(target)
            chrome.world = state.world
        }
        return chrome
    }

    /// The selected tab and world that the state file records, which another process may have changed.
    static func recordedSelection(home: BrowserHome) -> (target: String?, world: IsolatedWorld?)? {
        guard let data = try? Data(contentsOf: home.devToolsState), let state = try? JSONDecoder().decode(ChromeState.self, from: data) else { return nil }
        return (state.target, state.world)
    }

    /// Whether a state file exists, live or stale.
    static func hasRecord(home: BrowserHome) -> Bool { FileManager.default.fileExists(atPath: home.devToolsState.path) }

    private static func activePort(_ profile: URL) -> (Int, String)? {
        let lines = (try? String(contentsOf: profile.appendingPathComponent("DevToolsActivePort"), encoding: .utf8))?.split(separator: "\n") ?? []
        guard lines.count == 2, let port = Int(lines[0]), (1...65535).contains(port), lines[1].hasPrefix("/devtools/browser/"),
              UUID(uuidString: String(lines[1].dropFirst("/devtools/browser/".count))) != nil else { return nil }
        return (port, String(lines[1]))
    }
    /// A previous Chrome can leave DevToolsActivePort behind. Check that this pid listens there.
    private static func listens(pid: pid_t, port: Int) -> Bool {
        let listener = runTool("/usr/sbin/lsof", ["-nP", "-a", "-p", "\(pid)", "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN", "-Fn"], timeout: 2)
        return listener.status == 0 && listener.output.split(separator: "\n").contains("n127.0.0.1:\(port)")
    }

    private func connect() throws {
        guard let state else { throw BrowserError(.browser, "Not connected to the devtools Chrome.") }
        let url = try ownedDebuggerURL("ws://127.0.0.1:\(state.port)\(state.path)", port: state.port)
        endpoint = url
        let task = transport.webSocketTask(with: url); task.maximumMessageSize = 64 * 1024 * 1024
        socket = task; task.resume(); receive(task)
    }

    private func save() {
        guard var state else { return }
        state.target = targetID
        state.world = world
        self.state = state
        guard let data = try? JSONEncoder().encode(state) else { return }
        FileManager.default.createFile(atPath: home.devToolsState.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    func quit() throws {
        guard let state, let pid else { throw BrowserError(.browser, "Could not verify the owned devtools Chrome PID.") }
        _ = try? send("Browser.close", timeout: 2)
        func gone() -> Bool { process.map { !$0.isRunning } ?? (startIdentity(pid) != state.start) }
        for _ in 0..<20 where !gone() { usleep(50_000) }
        if !gone() {
            guard self.pid == pid else { throw BrowserError(.browser, "The devtools Chrome PID changed before termination.") }
            kill(pid, SIGTERM)
            for _ in 0..<40 where !gone() { usleep(50_000) }
        }
        guard gone() else { throw BrowserError(.browser, "The owned devtools Chrome is still running after the quit request.") }
        socket?.cancel(with: .goingAway, reason: nil)
        try? FileManager.default.removeItem(at: home.devToolsState)
        self.state = nil
        didQuit = true
    }

    // MARK: Debugger messages

    func pages() throws -> [[String: Any]] {
        (try send("Target.getTargets").dicts("targetInfos") ?? []).filter { $0.str("type") == "page" }
    }
    private func attach(_ id: String) throws {
        if let previous = lock.withLock({ sessionID }) { _ = try? send("Target.detachFromTarget", ["sessionId": previous]) }
        targetID = id
        world = nil
        lock.withLock { sessionID = nil; requestOrder.removeAll(); requestRows.removeAll() }
        guard let session = try send("Target.attachToTarget", ["targetId": id, "flatten": true]).str("sessionId") else { throw BrowserError(.missingTab, missingTab) }
        lock.withLock { sessionID = session }
        _ = try cdp("Network.enable", [:])
    }
    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] res in
            guard let self else { return }
            guard case .success(let msg) = res else {
                self.lock.withLock { self.sessionID = nil; self.waiters.values.forEach { $0.signal() } }
                return
            }
            if case .string(let text) = msg, let obj = parseJSONDict(Data(text.utf8)) { self.handle(obj) }
            self.receive(task)
        }
    }
    private func send(_ method: String, _ params: [String: Any] = [:], session: String? = nil, timeout: Double = 20) throws -> [String: Any] {
        // URLSession reports a ws:// request as http://, so compare the parts that name the owned listener.
        guard pid != nil, let endpoint, let socket, let sent = socket.originalRequest?.url,
              sent.host == endpoint.host, sent.port == endpoint.port, sent.path == endpoint.path else { throw BrowserError(.browser, "Not connected to the devtools Chrome.") }
        let waiter = DispatchSemaphore(value: 0), id = lock.withLock { nextID += 1; waiters[nextID] = waiter; return nextID }
        var command: [String: Any] = ["id": id, "method": method, "params": params]
        command["sessionId"] = session
        let data = try JSONSerialization.data(withJSONObject: command)
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
        let ok = waiter.wait(timeout: .now() + timeout) == .success
        let reply = lock.withLock { waiters[id] = nil; return replies.removeValue(forKey: id) }
        guard ok, let reply else { throw BrowserError(.browser, "\(method): no answer from the devtools Chrome.") }
        if let err = reply.dict("error") {
            let message = "\(err["message"] ?? err)"
            throw BrowserError(message.contains("Session with given id not found") ? .missingTab : .browser, "\(method): \(message)")
        }
        return reply.dict("result") ?? [:]
    }
    private func handle(_ msg: [String: Any]) {
        lock.withLock {
            if let id = msg.int("id") { if let waiter = waiters[id] { replies[id] = msg; waiter.signal() }; return }
            let p = msg.dict("params") ?? [:]
            if msg.str("method") == "Target.detachedFromTarget", p.str("sessionId") == sessionID { sessionID = nil; return }
            guard let sessionID, msg.str("sessionId") == sessionID else { return }
            switch msg.str("method") {
            case "Network.requestWillBeSent":
                guard let id = p.str("requestId"), let req = p.dict("request") else { return }
                if requestRows[id] == nil { requestOrder.append(id) }
                requestRows[id] = ["id": id, "method": req["method"] ?? "", "url": req["url"] ?? "", "type": p["type"] ?? ""]
                if requestOrder.count > 500 { requestRows[requestOrder.removeFirst()] = nil }
            case "Network.responseReceived":
                guard let id = p.str("requestId"), let res = p.dict("response") else { return }
                requestRows[id]?["status"] = res["status"]; requestRows[id]?["mime"] = res["mimeType"]
            case "Network.loadingFailed": if let id = p.str("requestId") { requestRows[id]?["failed"] = p["errorText"] }
            default: return
            }
        }
    }

    // MARK: CDPTransport

    func cdp(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        guard let session = lock.withLock({ sessionID }) else { throw BrowserError(.missingTab, missingTab) }
        do { return try send(method, params, session: session) }
        catch let error as BrowserError {
            if lock.withLock({ sessionID != session }) { throw BrowserError(.missingTab, missingTab) }
            throw error
        }
    }
    func requests() throws -> [[String: Any]] {
        try lock.withLock {
            guard sessionID != nil else { throw BrowserError(.missingTab, missingTab) }
            return requestOrder.compactMap { requestRows[$0] }
        }
    }
    func tabs() throws -> String {
        let lines = try pages().map { "\($0["targetId"] ?? "")\($0.str("targetId") == targetID ? " *" : "") \($0["title"] ?? "") — \($0["url"] ?? "")" }
        return "Tabs (id, * = the tab BrowserHub works on):\n" + lines.joined(separator: "\n")
    }
    func nav(_ action: String, _ arg: String) throws {
        switch action {
        case "open":
            guard let id = try send("Target.createTarget", ["url": arg]).str("targetId") else { throw BrowserError(.browser, "The devtools Chrome did not open a tab.") }
            try attach(id); save()
        case "navigate": if let err = try cdp("Page.navigate", ["url": arg]).str("errorText") { throw BrowserError(.browser, "Could not open \(arg): \(err)") }
        case "select_tab", "close_tab":
            _ = try selectedDevToolsPage(arg, in: pages())
            if action == "select_tab" { _ = try send("Target.activateTarget", ["targetId": arg]); try attach(arg) }
            else {
                _ = try send("Target.closeTarget", ["targetId": arg])
                if arg == targetID { targetID = nil; world = nil; lock.withLock { sessionID = nil } }
            }
            save()
        case "reload": _ = try cdp("Page.reload", [:])
        default:
            // back and forward through the browser's history, as its buttons do; no page script runs.
            let history = try cdp("Page.getNavigationHistory", [:]), entries = history.dicts("entries") ?? []
            let index = (history.int("currentIndex") ?? 0) + (action == "back" ? -1 : 1)
            guard entries.indices.contains(index), let entry = entries[index].int("id") else { return }
            _ = try cdp("Page.navigateToHistoryEntry", ["entryId": entry])
        }
    }
}

/// Gives the `browser` tool its devtools engine, starting or finding the owned Chrome as mac-cu 2.3.0 did:
/// tab management may start Chrome; other actions need the selected tab; `quit` needs a running owned Chrome.
public final class DevToolsEngines {
    private let home: BrowserHome
    private var chrome: DevToolsChrome?
    private var started = false
    public init(home: BrowserHome = .standard) { self.home = home }

    public func engine(action: String) throws -> CDPEngine {
        let management = ["tabs", "open", "select_tab", "close_tab", "quit"].contains(action)
        let dt: DevToolsChrome
        if chrome?.didQuit == true { chrome = nil; started = false }
        if let existing = chrome, existing.pid != nil,
           DevToolsChrome.recordedSelection(home: home).map({ $0.target == existing.targetID && $0.world == existing.world }) ?? true {
            dt = existing
        } else if let adopted = try DevToolsChrome.adopt(home: home, attachSelected: !management) {
            dt = adopted
        } else {
            if action == "quit" { throw BrowserError(.browser, "There is no running devtools Chrome owned by BrowserHub.") }
            let previous = started || DevToolsChrome.hasRecord(home: home)
            if previous && !management { throw BrowserError(.missingTab, missingTab) }
            dt = try DevToolsChrome.launch(home: home, selectInitialTab: !previous)
        }
        chrome = dt; started = true
        if !management {
            _ = try selectedDevToolsPage(dt.targetID, in: dt.pages())
            guard dt.isAttached else { throw BrowserError(.missingTab, missingTab) }
        }
        return CDPEngine(dt)
    }
}
