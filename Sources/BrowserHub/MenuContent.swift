import BrowserKit
import Foundation

struct MenuContent {
    let korean: Bool

    func text(_ english: String, _ translation: String) -> String {
        korean ? translation : english
    }

    private func label(_ identity: SessionIdentity) -> String {
        let name = identity.label.components(separatedBy: .controlCharacters).joined(separator: " ")
        return "\(name) (\(identity.pid))"
    }

    func snapshot(sessions: [SessionIdentity], holders: [String: SessionIdentity], queues: [String: [SessionIdentity]])
        -> ActivitySummary {
        var writes: [String] = []
        for engine in Set(holders.keys).union(queues.keys).sorted() {
            let name = engine.hasPrefix("browser:") ? String(engine.dropFirst(8)) : engine
            if let holder = holders[engine] {
                writes.append("\(name) · \(text("Active", "실행 중")) · \(label(holder))")
            }
            for (index, waiter) in (queues[engine] ?? []).enumerated() {
                writes.append("\(name) · #\(index + 1) · \(label(waiter))")
            }
        }
        return ActivitySummary(
            sessions: sessions.sorted { $0.pid < $1.pid }.map(label),
            waiting: queues.values.reduce(0) { $0 + $1.count },
            writes: writes
        )
    }

    func profiles(_ flags: [Bool]) -> String {
        let count = flags.filter(\.self).count
        let linked = text("\(count) connected", "\(count)개 연결됨")
        if flags.contains(false) {
            let mismatch = text("Different host", "다른 설치본에 연결됨")
            return count == 0 ? mismatch : "\(linked) · \(mismatch)"
        }
        return count == 0 ? text("Disconnected", "연결 안 됨") : linked
    }
}

struct ActivitySummary: Equatable {
    let sessions: [String]
    let waiting: Int
    let writes: [String]
}
