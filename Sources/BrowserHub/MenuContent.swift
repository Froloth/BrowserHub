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

    /// One line per open backend session, with who controls it and how a person returns control.
    func backends(_ rows: [BackendSessionRow]) -> [String] {
        rows.map { row in
            let name = "\(row.backend) · \(row.session) · \(row.detail)"
            guard let person = row.person else { return name + " · " + text("Agent", "에이전트") }
            let release: String, recover: String
            if row.backend == "chromium" {
                release = "browserctl tui --session \(row.session) → h"
                recover = "browserctl handback --session \(row.session) --force"
            } else {
                let command = "browserctl browser --backend webkit --session \(row.session) control release"
                release = command + " --owner \(person)"
                recover = command + " --force"
            }
            return name + " · " + text("\(person) controls it. Return: ", "\(person) 제어 중. 돌려주기: ") + release
                + text(". If that terminal is gone, the person recovers with: ", ". 그 터미널이 없으면 사람이 복구: ") + recover
        }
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
