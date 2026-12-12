import ABCore
import ABProtocol
import Testing

@Suite struct TelemetryProtocolTests {
    @Test func paramsOfTheTypedTelemetryRequestsAreAccepted() throws {
        var network = NetworkListParams(
            session: .default, tab: .first, filter: NetworkFilter(status: 200, urlContains: "/api", limit: 5))
        network.showSensitive = true
        try CommandCatalog.validate(try JSONValue(encoding: network), for: .networkList)
        try CommandCatalog.validate(
            try JSONValue(encoding: ConsoleListParams(session: .default, level: .error, limit: 3)), for: .consoleList)
        for method in [RPCMethod.networkClear, .consoleClear, .routeList, .routeClear, .emulateReset] {
            let params = PageTabParams(session: .default, tab: .first)
            try CommandCatalog.validate(try JSONValue(encoding: params), for: method)
        }
        let mock = RouteAction.mock(MockResponse(status: 201, body: "x", headers: [HTTPHeader(name: "A", value: "1")]))
        let route = RouteAddParams(session: .default, pattern: try RoutePattern(parsing: "*/api/*"), action: mock)
        try CommandCatalog.validate(try JSONValue(encoding: route), for: .routeAdd)
        #expect(try route.routeAction() == mock)
        try CommandCatalog.validate(
            try JSONValue(encoding: RouteRemoveParams(session: .default, id: "r1")), for: .routeRemove)
        let viewport = try ViewportOverride(width: 390, height: 844, deviceScaleFactor: 2.5, mobile: true)
        let emulate = EmulateViewportParams(session: .default, viewport: viewport)
        try CommandCatalog.validate(try JSONValue(encoding: emulate), for: .emulateViewport)
        #expect(try emulate.viewport() == viewport)
        try CommandCatalog.validate(
            try JSONValue(encoding: EmulateUserAgentParams(session: .default, userAgent: "UA")), for: .emulateUserAgent)
    }

    @Test func paramsOfTheTypedEventRequestsAreAccepted() throws {
        let filter = SessionEventFilter(since: 4, kinds: [.navigated, .consoleAdded])
        let list = EventsListParams(session: .default, filter: filter, limit: 10)
        try CommandCatalog.validate(try JSONValue(encoding: list), for: .eventsList)
        #expect(try list.filter() == filter)
        let subscribe = EventsSubscribeParams(session: .default, filter: filter, maxEvents: 2, timeoutMs: 500)
        try CommandCatalog.validate(try JSONValue(encoding: subscribe), for: .eventsSubscribe)
        #expect(try subscribe.filter() == filter)
        let live = EventsSubscribeParams(session: .default)
        #expect(live.since == nil)
        #expect(try live.filter() == SessionEventFilter())

        var negative = list
        negative.since = -1
        #expect(throws: ABError.self) { try negative.filter() }
        var unknown = list
        unknown.kinds = ["bogus"]
        #expect(throws: ABError.self) { try unknown.filter() }
    }

    @Test func routeActionsAreCheckedAgainstTheirOptions() throws {
        let pattern = try RoutePattern(parsing: "*")
        var block = RouteAddParams(session: .default, pattern: pattern, action: .block)
        #expect(try block.routeAction() == .block)
        block.status = 404
        #expect(throws: ABError.self) { try block.routeAction() }
        var mock = RouteAddParams(session: .default, pattern: pattern, action: .continue)
        mock.action = "mock"
        #expect(try mock.routeAction() == .mock(MockResponse()))
        mock.headers = ["Broken"]
        #expect(throws: ABError.self) { try mock.routeAction() }
        mock.headers = nil
        mock.status = 99
        #expect(throws: ABError.self) { try mock.routeAction() }
        mock.action = "redirect"
        let error = #expect(throws: ABError.self) { try mock.routeAction() }
        #expect(error?.code == .invalidArguments)
    }

    @Test func scalesMustBeNumbers() {
        let error = #expect(throws: ABError.self) {
            try CommandCatalog.validate(
                ["session": "default", "width": 10, "height": 10, "scale": "2"], for: .emulateViewport)
        }
        #expect(error?.message == "the parameter scale of emulate.viewport must be a number")
        #expect(throws: Never.self) {
            try CommandCatalog.validate(
                ["session": "default", "width": 10, "height": 10, "scale": 1.5], for: .emulateViewport)
        }
    }

    @Test func eventStreamFramesRoundTrip() throws {
        var event = SessionEvent(.consoleAdded, session: .default, tab: .first)
        event.seq = 3
        event.console = ConsoleEntry(level: .warning, source: .console, text: "careful", timestampMs: 9)
        let frames = [
            EventStreamFrame(event: event),
            EventStreamFrame(end: EventStreamEnd(reason: .maxEvents, delivered: 1, dropped: 0))
        ]
        for frame in frames {
            let bytes = try RPCCodec.encode(frame)
            #expect(!bytes.contains(UInt8(ascii: "\n")))
            #expect(try RPCCodec.decodeEventFrame(bytes) == frame)
        }
        let malformed = #expect(throws: ABError.self) { try RPCCodec.decodeEventFrame(Array("nope".utf8)) }
        #expect(malformed?.code == .daemonUnreachable)
    }
}
