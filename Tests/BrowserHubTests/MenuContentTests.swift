@testable import BrowserHub
import BrowserKit
import Testing

struct MenuContentTests {
    @Test func sessionsAndFIFOKeepDistinctOrders() {
        let menu = MenuContent(korean: false)
        func client(_ pid: Int32) -> SessionIdentity {
            SessionIdentity(agent: "CLI", session: "private", project: "demo", pid: pid, processStart: nil)
        }
        let rows = menu.rows(sessions: [client(3), client(1), client(2)],
                             holders: ["browser:extension": client(2)],
                             queues: ["browser:extension": [client(3), client(1)]])
        #expect(rows == [
            "Connected Sessions · 3", "CLI · demo (1)", "CLI · demo (2)", "CLI · demo (3)", "Write Queue",
            "extension · Active · CLI · demo (2)", "extension · #1 · CLI · demo (3)", "extension · #2 · CLI · demo (1)"
        ])
    }

    @Test func idleAndHostCompatibility() {
        let menu = MenuContent(korean: true)
        #expect(menu.rows(sessions: [], holders: [:], queues: [:]) == ["연결된 세션 · 0", "쓰기 대기열", "대기 중인 작업 없음"])
        #expect(menu.profiles([]) == "연결 안 됨")
        #expect(menu.profiles([false]) == "다른 설치본에 연결됨")
        #expect(menu.profiles([true, false]) == "1개 연결됨 · 다른 설치본에 연결됨")
        #expect(menu.profiles([true, true]) == "2개 연결됨")
    }
}
