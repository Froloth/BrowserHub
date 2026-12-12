// Coordination between agent sessions that share a browser engine. Follows mac-pilot 6965390 CoordinationQueue.swift
// and Daemon.swift (see THIRD_PARTY_NOTICES.md): write actions hold `browser:<engine>` one session at a time in FIFO
// order, read actions never wait, and the holder's result names the sessions waiting behind it.
import Darwin
import Foundation

/// The agent session behind one MCP connection.
public struct SessionIdentity: Codable, Equatable, Sendable {
    public var agent: String, session: String, project: String, pid: Int32, processStart: Double?
    public init(agent: String, session: String, project: String, pid: Int32, processStart: Double?) {
        (self.agent, self.session, self.project, self.pid, self.processStart) = (agent, session, project, pid, processStart)
    }
    public var label: String { project.isEmpty ? agent : "\(agent) · \(project)" }

    /// Identifies the agent from its environment, as mac-cu does. `parent` is the process that started the MCP server.
    public static func detect(environment env: [String: String] = ProcessInfo.processInfo.environment,
                              directory: String = FileManager.default.currentDirectoryPath,
                              parent: Int32 = getppid()) -> SessionIdentity {
        func has(_ prefixes: String...) -> Bool { env.keys.contains { key in prefixes.contains { key.hasPrefix($0) } } }
        func first(_ keys: String...) -> String? { keys.lazy.compactMap { env[$0] }.first { !$0.isEmpty } }
        var agent: String?, session: String?
        if env["CLAUDECODE"] != nil || has("CLAUDE_CODE_") {
            agent = "Claude Code"; session = first("CLAUDE_CODE_HOST_SESSION_ID", "CLAUDE_CODE_SESSION_ID")
        } else if has("CODEX_") {
            agent = "Codex"; session = first("CODEX_SESSION_ID", "CODEX_THREAD_ID")
        }
        if let paseo = first("PASEO_AGENT_ID") { agent = agent.map { "\($0) via Paseo" } ?? "Paseo"; session = paseo }
        let dir = first("CLAUDE_PROJECT_DIR", "PASEO_AGENT_CWD") ?? directory
        let project = dir == "/" || dir == NSHomeDirectory() ? "" : URL(fileURLWithPath: dir).lastPathComponent
        // Each MCP server process is its own session even when two share one agent session ID.
        return SessionIdentity(agent: agent ?? "terminal", session: "\(session ?? "pid \(parent)")#\(getpid())",
                               project: project, pid: getpid(), processStart: processStartTime(getpid()))
    }
}

public func processStartTime(_ pid: Int32) -> Double? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard pid > 0, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let tv = info.kp_proc.p_un.__p_starttime
    let value = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
    return value > 0 ? value : nil
}
/// Whether `pid` still runs and, when `start` is known, is the same process.
func isProcessAlive(_ pid: Int32, start: Double?) -> Bool {
    guard pid > 0 else { return false }
    if kill(pid, 0) != 0 && errno == ESRCH { return false }
    guard let start, let now = processStartTime(pid) else { return true }
    return abs(now - start) < 0.5
}

/// Write actions of the `browser` tool. Every other action reads and never waits.
let browserReadActions: Set = ["tabs", "page", "screenshot", "network", "response_body", "console", "cookies", "wait"]

/// One session waiting for a resource that another session holds.
public struct CoordinationWait: Equatable {
    public let resource: String, waiter: SessionIdentity, position: Int
}

/// Who may use a browser engine now. The daemon's `QueueCoordination` is the one implementation; tests use it too.
public protocol BrowserCoordination: AnyObject {
    /// Waits in FIFO order up to `seconds` and takes `resource`. Returns the seconds waited.
    /// Throws `.busy` naming the holder when the time runs out.
    func acquire(_ resource: String, by holder: SessionIdentity, purpose: String, seconds: Double) throws -> Double
    func release(_ resource: String, by session: String)
    /// Sessions waiting for resources that `session` holds now.
    func waiting(behind session: String) -> [CoordinationWait]
}

func busyError(_ resource: String, holder: SessionIdentity?, position: Int) -> BrowserError {
    let who = holder.map { "\($0.label) (PID \($0.pid))" } ?? "another session"
    return BrowserError(.busy, "\(resourceLabel(resource)) is held by \(who), queue #\(position). Retry after they finish or increase wait.")
}
func resourceLabel(_ resource: String) -> String { resource.hasPrefix("browser:") ? "Browser engine \(resource.dropFirst(8))" : resource }

/// FIFO queue in one process (the daemon). Dead holders and waiters are dropped when their process is gone.
/// Its state is guarded by one condition lock, so the daemon's threads and tasks share it.
public final class QueueCoordination: BrowserCoordination, @unchecked Sendable {
    private struct Ticket { let id = UUID(); let who: SessionIdentity }
    private let cond = NSCondition()
    private var holders: [String: SessionIdentity] = [:]
    private var queues: [String: [Ticket]] = [:]
    /// Called after any change, for a status view.
    public var onChange: (() -> Void)?
    public init() {}

    private func pruneLocked() {
        var changed = false
        for (r, h) in holders where !isProcessAlive(h.pid, start: h.processStart) { holders[r] = nil; changed = true }
        for (r, q) in queues {
            let live = q.filter { isProcessAlive($0.who.pid, start: $0.who.processStart) }
            if live.count != q.count { queues[r] = live; changed = true }
        }
        if changed { cond.broadcast() }
    }

    public func acquire(_ resource: String, by holder: SessionIdentity, purpose: String, seconds: Double) throws -> Double {
        let start = Date(), deadline = start.addingTimeInterval(max(0, seconds))
        let ticket = Ticket(who: holder)
        var announced = false
        cond.lock()
        defer { cond.unlock(); onChange?() }
        queues[resource, default: []].append(ticket)
        while true {
            pruneLocked()
            let free = holders[resource] == nil || holders[resource]?.session == holder.session
            if free, queues[resource]?.first?.id == ticket.id {
                queues[resource]?.removeFirst()
                holders[resource] = holder
                cond.broadcast()
                return Date().timeIntervalSince(start)
            }
            if Date() >= deadline {
                let position = (queues[resource]?.firstIndex { $0.id == ticket.id } ?? 0) + 1
                queues[resource]?.removeAll { $0.id == ticket.id }
                cond.broadcast()
                throw busyError(resource, holder: holders[resource] ?? queues[resource]?.first?.who, position: position)
            }
            if !announced { announced = true; cond.unlock(); onChange?(); cond.lock(); continue }
            _ = cond.wait(until: min(deadline, Date().addingTimeInterval(0.2)))
        }
    }

    public func release(_ resource: String, by session: String) {
        cond.withLock {
            if holders[resource]?.session == session { holders[resource] = nil; cond.broadcast() }
        }
        onChange?()
    }

    /// Releases everything of a session whose connection closed.
    public func releaseAll(_ session: String) {
        cond.withLock {
            for (r, h) in holders where h.session == session { holders[r] = nil }
            for (r, q) in queues { queues[r] = q.filter { $0.who.session != session } }
            cond.broadcast()
        }
        onChange?()
    }

    public func waiting(behind session: String) -> [CoordinationWait] {
        cond.withLock {
            pruneLocked()
            return holders.filter { $0.value.session == session }.keys.sorted().flatMap { r in
                (queues[r] ?? []).filter { $0.who.session != session }.enumerated().map { CoordinationWait(resource: r, waiter: $1.who, position: $0 + 1) }
            }
        }
    }

    /// Holders and queues, for the menu bar app and `browserctl status`.
    public func snapshot() -> (holders: [String: SessionIdentity], queues: [String: [SessionIdentity]]) {
        cond.withLock { pruneLocked(); return (holders, queues.mapValues { $0.map(\.who) }.filter { !$0.value.isEmpty }) }
    }
}
