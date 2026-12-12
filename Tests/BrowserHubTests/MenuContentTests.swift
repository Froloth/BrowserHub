@testable import BrowserHub
import BrowserKit
import Testing

struct MenuContentTests {
    private let menu = MenuContent(korean: false)

    private func client(_ pid: Int32, project: String = "demo") -> SessionIdentity {
        SessionIdentity(agent: "CLI", session: "private", project: project, pid: pid, processStart: nil)
    }

    @Test func sessionsAndFIFOKeepDistinctOrders() {
        let summary = menu.snapshot(
            sessions: [client(3), client(1), client(2)],
            holders: ["browser:extension": client(2)],
            queues: ["browser:extension": [client(3), client(1)], "browser:devtools": [client(4)]]
        )
        #expect(summary.sessions == ["CLI · demo (1)", "CLI · demo (2)", "CLI · demo (3)"])
        #expect(summary.waiting == 3)
        #expect(summary.writes == [
            "devtools · #1 · CLI · demo (4)", "extension · Active · CLI · demo (2)",
            "extension · #1 · CLI · demo (3)", "extension · #2 · CLI · demo (1)"
        ])
    }

    @Test func runningDoesNotCountAsWaitingAndLongNamesStayWhole() {
        let project = String(repeating: "브라우저", count: 40)
        let summary = menu.snapshot(
            sessions: [client(1, project: project + "\nend")], holders: ["browser:extension": client(2)], queues: [:]
        )
        #expect(summary.sessions == ["CLI · \(project) end (1)"])
        #expect(summary.waiting == 0)
        #expect(summary.writes == ["extension · Active · CLI · demo (2)"])
    }

    @Test func idleAndHostCompatibility() {
        let korean = MenuContent(korean: true)
        let empty = korean.snapshot(sessions: [], holders: [:], queues: [:])
        #expect(empty == ActivitySummary(sessions: [], waiting: 0, writes: []))
        #expect(korean.profiles([]) == "연결 안 됨")
        #expect(korean.profiles([false]) == "다른 설치본에 연결됨")
        #expect(korean.profiles([true, false]) == "1개 연결됨 · 다른 설치본에 연결됨")
        #expect(korean.profiles([true, true]) == "2개 연결됨")
    }
}
