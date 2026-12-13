// One resident process owns the coordination queue and the engines; every `browserctl mcp` is a client of its Unix
// socket (migration plan P1, option a). BrowserHub.app hosts the same daemon in BH-5. Socket layout and peer checks follow mac-pilot 6965390 Daemon.swift and Support.swift.
import Darwin
import Foundation
import Synchronization

private func withAddress<T>(_ socket: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(socket.path.utf8.prefix($0.count - 1))) }
    return withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}
private func writeLine(_ fd: Int32, _ obj: [String: Any]) -> Bool {
    guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return false }
    data.append(0x0a)
    return data.withUnsafeBytes { raw in
        var off = 0
        while off < raw.count { let n = write(fd, raw.baseAddress! + off, raw.count - off); if n <= 0 { return false }; off += n }
        return true
    }
}
/// Reads newline-delimited JSON objects until `each` returns false or the peer closes.
private final class LineReader {
    let fd: Int32; private var buf = Data()
    init(_ fd: Int32) { self.fd = fd }
    func next() -> [String: Any]? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let nl = buf.firstIndex(of: 0x0a) {
                let line = buf[buf.startIndex..<nl]; buf.removeSubrange(buf.startIndex...nl)
                return parseJSONDict(Data(line)) ?? [:]
            }
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            buf.append(contentsOf: chunk[0..<n])
        }
    }
}

extension BrowserHome {
    var daemonSocket: URL { folder.appendingPathComponent("daemon.sock") }
    var daemonLock: URL { folder.appendingPathComponent("daemon.lock") }
}

/// The resident menu reads these connections and the same FIFO as the command-line status view.
public final class DaemonActivity: Sendable {
    private let ready = DispatchSemaphore(value: 0)
    public init() {}
    public func waitUntilReady() { ready.wait() }
    fileprivate func didStart() { ready.signal() }
    public let queue = QueueCoordination()
    fileprivate let connections = Mutex<[Int32: SessionIdentity]>([:])
    public var sessions: [SessionIdentity] { connections.withLock { Array($0.values) } }
    fileprivate let backendRoutes = Mutex<[HostedEngine]>([])
    /// The open sessions of the backend routes. Call it off the main thread: a route may wait for it.
    public func backendSessions() -> [BackendSessionRow] {
        backendRoutes.withLock { $0 }.flatMap { $0.sessionRows() }
    }
}

/// Runs the daemon until it has had no client for `idleSeconds` and `daemonExtension` has nothing open. Exits when
/// another daemon still owns `home` after 10 s. Menu launches yield immediately and do not idle out.
public func runBrowserDaemon(home: BrowserHome = .standard, idleSeconds: Double = 60, daemonExtension: DaemonExtension? = nil, menu: DaemonActivity? = nil) -> Never {
    signal(SIGPIPE, SIG_IGN)
    try? FileManager.default.createDirectory(at: home.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let lock = open(home.daemonLock.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard lock >= 0, lockDaemon(lock, waitingUpTo: menu == nil ? 10 : 0) else { exit(0) }
    ftruncate(lock, 0); _ = "\(getpid())\n".withCString { write(lock, $0, strlen($0)) }
    unlink(home.daemonSocket.path)
    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    guard server >= 0, home.daemonSocket.path.utf8.count < 104,
          withAddress(home.daemonSocket, { bind(server, $0, $1) }) == 0, chmod(home.daemonSocket.path, 0o600) == 0, listen(server, 16) == 0
    else { exit(1) }
    let activity = menu ?? DaemonActivity()
    let queue = activity.queue, engines = DevToolsEngines(home: home), extensions = ExtensionEngines(home: home)
    let appleEvents = AppleEventsEngines(), engineLock = NSLock()
    daemonExtension?.start(coordination: queue, exit: { unlink(home.daemonSocket.path); exit(0) })
    let routes = (daemonExtension?.hostedEngines ?? [:]).filter { $0.key.hasPrefix("backend:") }.sorted { $0.key < $1.key }
    activity.backendRoutes.withLock { $0 = routes.map(\.value) }
    let state = NSLock(); var clients = 0, lastSeen = Date()
    if let menu {
        // Only the lock owner enters AppKit. The menu stays until Quit or daemon stop.
        menu.didStart()
    } else {
        Thread.detachNewThread {
            while true {
                sleep(1)
                if daemonExtension?.keepsDaemonAlive == true { state.withLock { lastSeen = Date() }; continue }
                if state.withLock({ clients == 0 && Date().timeIntervalSince(lastSeen) > idleSeconds }) {
                    daemonExtension?.stop(); unlink(home.daemonSocket.path); exit(0)
                }
            }
        }
    }
    while true {
        let client = accept(server, nil, nil)
        guard client >= 0 else { continue }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
        state.withLock { clients += 1 }
        Thread.detachNewThread {
            if let daemonExtension, let line = peekFirstLine(client), daemonExtension.claims(line) {
                daemonExtension.serve(client)
                state.withLock { clients -= 1; lastSeen = Date() }
                return
            }
            let reader = LineReader(client)
            var session: BrowserSession?
            while let msg = reader.next() {
                if let hello = msg["hello"], let data = try? JSONSerialization.data(withJSONObject: hello),
                   let who = try? JSONDecoder().decode(SessionIdentity.self, from: data) {
                    activity.connections.withLock { $0[client] = who }
                    session = BrowserSession(identity: who, tool: BrowserTool(devTools: engines, extensions: extensions, appleEvents: appleEvents, hosted: daemonExtension?.hostedEngines ?? [:]), coordination: queue, engineLock: engineLock)
                    _ = writeLine(client, ["ok": true])
                } else if msg["status"] != nil {
                    let snap = queue.snapshot()
                    _ = writeLine(client, ["holders": snap.holders.mapValues { $0.label }, "queues": snap.queues.mapValues { $0.map(\.label) }])
                } else if let args = msg["args"] as? [String: Any], let session {
                    guard writeLine(client, ["result": session.call(args)]) else { break }
                } else { _ = writeLine(client, ["error": "Send hello first."]) }
            }
            if let session { queue.releaseAll(session.identity.session) }
            activity.connections.withLock { $0[client] = nil }
            close(client)
            state.withLock { clients -= 1; lastSeen = Date() }
        }
    }
}

/// A `browserctl mcp` session's connection to the daemon, which it starts when none answers.
public final class DaemonClient {
    private let home: BrowserHome, identity: SessionIdentity, executable: String
    private var fd: Int32 = -1
    private var reader: LineReader?
    public init(home: BrowserHome = .standard, identity: SessionIdentity, executable: String) {
        (self.home, self.identity, self.executable) = (home, identity, executable)
    }

    private func connectOnce() -> Bool {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard withAddress(home.daemonSocket, { connect(s, $0, $1) }) == 0 else { close(s); return false }
        let r = LineReader(s)
        guard let hello = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(identity)),
              writeLine(s, ["hello": hello]), r.next()?["ok"] as? Bool == true else { close(s); return false }
        (fd, reader) = (s, r)
        return true
    }
    private func spawnDaemon() {
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr); defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions); defer { posix_spawn_file_actions_destroy(&actions) }
        for target in [0, 1, 2] { posix_spawn_file_actions_addopen(&actions, Int32(target), "/dev/null", target == 0 ? O_RDONLY : O_WRONLY, 0) }
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable), strdup("daemon"), nil]
        defer { argv.forEach { free($0) } }
        var env = ProcessInfo.processInfo.environment; env["BROWSERHUB_HOME"] = home.folder.path
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0)=\($1)") } + [nil]
        defer { envp.forEach { free($0) } }
        posix_spawn(&pid, executable, &actions, &attr, argv, envp)
    }
    /// Whether the open connection was closed by the daemon (it exited between calls).
    private func closedByPeer() -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, 0) > 0
    }
    private func ensure() throws {
        if fd >= 0, closedByPeer() { close(fd); fd = -1; reader = nil }
        if fd >= 0 { return }
        if connectOnce() { return }
        spawnDaemon()
        for _ in 0..<50 { usleep(100_000); if connectOnce() { return } }
        throw BrowserError(.browser, "The BrowserHub daemon did not start.")
    }

    /// Make an installed MCP session visible before its first tool call. A failed start is retried by call().
    public func startSession() { try? ensure() }

    /// Holders and queues from the daemon, or nil when no daemon runs.
    public func status() -> [String: Any]? {
        guard connectOnce(), writeLine(fd, ["status": true]) else { return nil }
        return reader?.next()
    }

    public func call(_ args: [String: Any]) -> [String: Any] {
        do { try ensure() } catch { return ["content": [["type": "text", "text": "\(error)"]], "isError": true] }
        if writeLine(fd, ["args": args]), let reply = reader?.next(), let result = reply["result"] as? [String: Any] { return result }
        close(fd); fd = -1; reader = nil
        return ["content": [["type": "text", "text": "The BrowserHub daemon stopped during this call; it may or may not have run. Read the page before you retry."]],
                "isError": true, "structuredContent": ["effect": "unverifiable"]]
    }
}
