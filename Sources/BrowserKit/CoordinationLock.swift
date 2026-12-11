// P1 option (b): every `browserctl mcp` process coordinates through files. A flock on `lock` gives ownership (the kernel
// drops it when the holder dies), ticket files ordered by creation time give FIFO order, and `holder.json` names the holder.
import Darwin
import Foundation

public final class LockCoordination: BrowserCoordination {
    private let folder: URL
    private var held: [String: Int32] = [:]
    private let me: NSLock = NSLock()
    public init(home: BrowserHome) { folder = home.folder.appendingPathComponent("coordination") }

    private func dir(_ resource: String) -> URL { folder.appendingPathComponent(resource.replacingOccurrences(of: ":", with: "-")) }

    private func tickets(_ resource: String) -> [(URL, SessionIdentity)] {
        let d = dir(resource).appendingPathComponent("tickets")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        return names.compactMap { name in
            let url = d.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let who = try? JSONDecoder().decode(SessionIdentity.self, from: data) else { return nil }
            if !isProcessAlive(who.pid, start: who.processStart) { try? FileManager.default.removeItem(at: url); return nil }
            return (url, who)
        }
    }

    public func acquire(_ resource: String, by holder: SessionIdentity, purpose: String, seconds: Double) throws -> Double {
        if me.withLock({ held[resource] != nil }) { return 0 }
        let d = dir(resource), start = Date(), deadline = start.addingTimeInterval(max(0, seconds))
        try FileManager.default.createDirectory(at: d.appendingPathComponent("tickets"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(d.appendingPathComponent("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BrowserError(.browser, "Could not open the coordination lock of \(resource).") }
        let ticket = d.appendingPathComponent("tickets/\(String(format: "%020llu", clock_gettime_nsec_np(CLOCK_REALTIME)))-\(getpid()).json")
        try JSONEncoder().encode(holder).write(to: ticket)
        defer { try? FileManager.default.removeItem(at: ticket) }
        while true {
            let queue = tickets(resource)
            if queue.first?.0.lastPathComponent == ticket.lastPathComponent, flock(fd, LOCK_EX | LOCK_NB) == 0 {
                try? JSONEncoder().encode(holder).write(to: d.appendingPathComponent("holder.json"))
                me.withLock { held[resource] = fd }
                return Date().timeIntervalSince(start)
            }
            if Date() >= deadline {
                close(fd)
                let position = (queue.firstIndex { $0.0.lastPathComponent == ticket.lastPathComponent } ?? queue.count) + 1
                let current = (try? Data(contentsOf: d.appendingPathComponent("holder.json"))).flatMap { try? JSONDecoder().decode(SessionIdentity.self, from: $0) }
                throw busyError(resource, holder: current, position: position)
            }
            usleep(20_000)
        }
    }

    public func release(_ resource: String, by session: String) {
        guard let fd = me.withLock({ held.removeValue(forKey: resource) }) else { return }
        try? FileManager.default.removeItem(at: dir(resource).appendingPathComponent("holder.json"))
        flock(fd, LOCK_UN); close(fd)
    }

    public func waiting(behind session: String) -> [CoordinationWait] {
        me.withLock { Array(held.keys) }.sorted().flatMap { r in
            tickets(r).map(\.1).filter { $0.session != session }.enumerated().map { CoordinationWait(resource: r, waiter: $1, position: $0 + 1) }
        }
    }
}
