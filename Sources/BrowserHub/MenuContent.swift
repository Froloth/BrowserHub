import BrowserKit
import Foundation

struct MenuContent {
    let korean: Bool

    func text(_ english: String, _ translation: String) -> String {
        korean ? translation : english
    }

    func label(_ identity: SessionIdentity) -> String {
        let name = identity.label.components(separatedBy: .controlCharacters).joined(separator: " ")
        return "\(name.prefix(48))\(name.count > 48 ? "…" : "") (\(identity.pid))"
    }

    func rows(sessions: [SessionIdentity], holders: [String: SessionIdentity], queues: [String: [SessionIdentity]])
        -> [String] {
        var result = [text("Connected Sessions", "연결된 세션") + " · \(sessions.count)"]
        result += sessions.sorted { $0.pid < $1.pid }.map(label)
        result.append(text("Write Queue", "쓰기 대기열"))
        if holders.isEmpty && queues.isEmpty {
            result.append(text("No pending actions", "대기 중인 작업 없음"))
        }
        for engine in Set(holders.keys).union(queues.keys).sorted() {
            let name = engine.hasPrefix("browser:") ? String(engine.dropFirst(8)) : engine
            if let holder = holders[engine] {
                result.append("\(name) · \(text("Active", "실행 중")) · \(label(holder))")
            }
            for (index, waiter) in (queues[engine] ?? []).enumerated() {
                result.append("\(name) · #\(index + 1) · \(label(waiter))")
            }
        }
        return result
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
