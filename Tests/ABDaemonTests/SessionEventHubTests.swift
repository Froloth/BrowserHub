import ABChromium
import ABCore
import ABProtocol
import NIOPosix
import Synchronization
import Testing

@testable import ABDaemon

@Suite struct SessionEventHubTests {
    private static func hub() -> SessionEventHub {
        let tick = Mutex<Int64>(1_000)
        return SessionEventHub(session: .default) {
            tick.withLock { value in
                value += 1
                return value
            }
        }
    }

    private static func event(_ kind: SessionEventKind, _ url: String? = nil) -> SessionEvent {
        var event = SessionEvent(kind, session: .default, tab: .first)
        event.url = url
        return event
    }

    @Test func eventsAreNumberedInPostOrderAndTimestamped() async {
        let hub = Self.hub()
        hub.post(Self.event(.sessionOpened))
        hub.post(Self.event(.navigated, "https://a.test/"))
        hub.post(Self.event(.actionCompleted))
        let listed = await hub.events(SessionEventFilter(), limit: nil)
        #expect(listed.events.map(\.seq) == [1, 2, 3])
        #expect(listed.events.map(\.kind) == [.sessionOpened, .navigated, .actionCompleted])
        #expect(listed.events.map(\.timestampMs) == [1_001, 1_002, 1_003])
        #expect(listed.nextSeq == 4)
        let filtered = await hub.events(SessionEventFilter(since: 1, kinds: [.actionCompleted]), limit: nil)
        #expect(filtered.events.map(\.seq) == [3])
        #expect(await hub.events(SessionEventFilter(), limit: 2).events.map(\.seq) == [1, 2])
    }

    @Test func onlyTheNewestEventsAreRetained() async {
        let hub = Self.hub()
        for _ in 0..<(SessionEventLimits.retained + 10) {
            hub.post(Self.event(.consoleAdded))
        }
        let listed = await hub.events(SessionEventFilter(), limit: nil)
        #expect(listed.events.count == SessionEventLimits.retained)
        #expect(listed.events.first?.seq == 11)
        #expect(listed.nextSeq == UInt64(SessionEventLimits.retained + 11))
    }

    @Test func watchersReplayThenReceiveLiveEvents() async {
        let hub = Self.hub()
        hub.post(Self.event(.sessionOpened))
        hub.post(Self.event(.navigated))
        let subscription = await hub.subscribe(SessionEventFilter(kinds: [.navigated]), replay: true)
        #expect(subscription.nextSeq == 3)
        let live = await hub.subscribe(SessionEventFilter(), replay: false)
        hub.post(Self.event(.tabOpened))
        hub.post(Self.event(.navigated, "https://b.test/"))
        await hub.settle()
        #expect(await hub.subscriberCount == 2)

        var replayed: [UInt64] = []
        for await event in subscription.events {
            replayed.append(event.seq)
            if replayed.count == 2 { break }
        }
        #expect(replayed == [2, 4])
        var seen: [SessionEventKind] = []
        for await event in live.events {
            seen.append(event.kind)
            if seen.count == 2 { break }
        }
        #expect(seen == [.tabOpened, .navigated])
        await hub.unsubscribe(subscription.id)
        await hub.unsubscribe(live.id)
        #expect(await hub.subscriberCount == 0)
    }

    @Test func aSlowWatcherLosesTheOldestEventsAndCountsThem() async {
        let hub = Self.hub()
        let subscription = await hub.subscribe(SessionEventFilter(), replay: false)
        let total = SessionEventLimits.subscriberBuffer + 44
        for _ in 0..<total {
            hub.post(Self.event(.consoleAdded))
        }
        await hub.settle()
        #expect(await hub.droppedCount(of: subscription.id) == 44)
        var first: UInt64?
        for await event in subscription.events {
            first = event.seq
            break
        }
        #expect(first == 45)
        await hub.unsubscribe(subscription.id)
        #expect(await hub.droppedCount(of: subscription.id) == 44)
        #expect(await hub.droppedCount(of: subscription.id) == 0)
    }

    @Test func closingEndsEveryWatcherAndIgnoresLaterEvents() async {
        let hub = Self.hub()
        let subscription = await hub.subscribe(SessionEventFilter(), replay: false)
        await hub.close()
        var received = 0
        for await _ in subscription.events {
            received += 1
        }
        #expect(received == 0)
        hub.post(Self.event(.navigated))
        #expect(await hub.events(SessionEventFilter(), limit: nil).events.isEmpty)
        let late = await hub.subscribe(SessionEventFilter(), replay: true)
        for await _ in late.events {
            Issue.record("a closed hub delivers nothing")
        }
    }

    @Test func tabSignalsBecomeRedactedEvents() {
        var record = NetworkRecord(requestId: "1", url: "https://a.test/api", method: "GET", timestampMs: 1)
        record.requestHeaders = [HTTPHeader(name: "Authorization", value: "Bearer x")]
        let network = SessionEventHub.event(for: .network(record), tab: .first, session: .default)
        #expect(network.kind == .networkRecorded)
        #expect(network.url == "https://a.test/api")
        #expect(network.network?.requestHeaders.first?.value == "[REDACTED]")
        let dialog = PendingDialog(kind: .confirm, message: "Sure?", url: "https://a.test/")
        let opened = SessionEventHub.event(for: .dialogOpened(dialog), tab: .first, session: .default)
        #expect(opened.kind == .dialogOpened)
        #expect(opened.text == "Sure?")
        #expect(SessionEventHub.event(for: .dialogClosed, tab: .first, session: .default).kind == .dialogClosed)
        let entry = ConsoleEntry(level: .error, source: .exception, text: "boom", timestampMs: 1)
        #expect(SessionEventHub.event(for: .console(entry), tab: .first, session: .default).console == entry)
    }

    @Test func commandResultsBecomeEvents() throws {
        let click: JSONValue = [
            "tab": "t1", "url": "https://a.test/next", "generation": 2, "navigated": true, "domChanged": true,
            "openedTab": "t2"
        ]
        let clicked = CommandEvents.events(after: .pageClick, session: .default, result: click)
        #expect(clicked.map(\.kind) == [.actionCompleted, .navigated, .tabOpened])
        #expect(clicked.first?.text == "page.click")
        let second = try TabID(parsing: "t2")
        #expect(clicked.last?.tab == second)

        let opened: JSONValue = ["tab": "t1", "url": "https://a.test/", "title": "A", "generation": 1, "navigated": true]
        let navigated = CommandEvents.events(after: .pageOpen, session: .default, result: opened)
        #expect(navigated.map(\.kind) == [.navigated])
        #expect(navigated.first?.title == "A")
        var unchanged = opened
        if case .object(var object) = unchanged {
            object["navigated"] = false
            unchanged = .object(object)
        }
        #expect(CommandEvents.events(after: .pageReload, session: .default, result: unchanged).isEmpty)

        let tab: JSONValue = ["tab": ["id": "t3", "url": "about:blank", "title": "", "active": true]]
        #expect(CommandEvents.events(after: .tabSwitch, session: .default, result: tab).first?.kind == .tabSwitched)
        let closed = CommandEvents.events(
            after: .tabClose, session: .default, result: ["closedTab": "t3", "activeTab": "t1"])
        #expect(closed.first?.kind == .tabClosed)
        #expect(closed.first?.text == "active t1")
        #expect(CommandEvents.events(after: .cookieList, session: .default, result: [:]).isEmpty)
    }
}

/// The event commands answer without starting a browser.
@Suite struct EventRouterTests {
    private static func greetedRouter() throws -> Router {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/nonexistent/froloth-browser-tests"], userHome: "/nonexistent")
        return Router(
            configuration: try DaemonConfiguration(paths: paths, buildID: "test-build", environment: [:]),
            sessions: SessionManager(paths: paths, environment: [:], group: .singleton),
            shutdown: ShutdownRequest())
    }

    private static func ask(_ router: Router, _ method: String, _ params: JSONValue) async throws -> ABError? {
        var greeted = true
        let frame = try RPCCodec.encode(RPCRequest(id: 1, method: method, params: params))
        do {
            _ = try await router.respond(to: frame, greeted: &greeted).response.get()
            return nil
        } catch {
            return error
        }
    }

    @Test func eventsOfAnUnknownSessionAreSessionNotFound() async throws {
        let router = try Self.greetedRouter()
        #expect(try await Self.ask(router, "events.list", ["session": "nobody"])?.code == .sessionNotFound)
        #expect(try await Self.ask(router, "events.subscribe", ["session": "nobody"])?.code == .sessionNotFound)
        #expect(try await Self.ask(router, "events.list", ["session": "a", "limit": 0])?.code == .invalidArguments)
        #expect(try await Self.ask(router, "events.list", ["session": "a", "kinds": ["x"]])?.code == .invalidArguments)
        #expect(
            try await Self.ask(router, "events.subscribe", ["session": "a", "maxEvents": 0])?.code == .invalidArguments)
    }

    @Test func badInterceptionAndEmulationParamsFailBeforeTheBrowser() async throws {
        let router = try Self.greetedRouter()
        let cases: [(String, JSONValue)] = [
            ("route.add", ["session": "a", "pattern": "*", "action": "explode"]),
            ("route.add", ["session": "a", "pattern": "", "action": "block"]),
            ("route.add", ["session": "a", "pattern": "*", "action": "block", "status": 200]),
            ("emulate.viewport", ["session": "a", "width": 0, "height": 10]),
            ("emulate.ua", ["session": "a", "userAgent": ""]),
            ("network.list", ["session": "a", "limit": 501]),
            ("network.list", ["session": "a", "status": 42]),
            ("console.list", ["session": "a", "level": "fatal"])
        ]
        for (method, params) in cases {
            #expect(try await Self.ask(router, method, params)?.code == .invalidArguments, "\(method) \(params)")
        }
        #expect(try await Self.ask(router, "network.list", ["session": "a"])?.code == .sessionNotFound)
    }
}
