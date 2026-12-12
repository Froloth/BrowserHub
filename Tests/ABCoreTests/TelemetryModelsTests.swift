import ABCore
import Foundation
import Testing

@Suite struct TelemetryModelsTests {
    @Test func theRingKeepsTheNewestElementsAndCountsDrops() {
        var ring = TelemetryRing<Int>(capacity: 3)
        for value in 1...5 {
            ring.append(value)
        }
        #expect(ring.elements == [3, 4, 5])
        #expect(ring.droppedCount == 2)
        #expect(ring.updateLast(where: { $0 < 5 }, change: { $0 *= 10 }) == 40)
        #expect(ring.elements == [3, 40, 5])
        #expect(ring.updateLast(where: { $0 > 100 }, change: { $0 = 0 }) == nil)
        #expect(ring.removeAll() == 3)
        #expect(ring.elements.isEmpty)
        #expect(ring.droppedCount == 0)
        #expect(TelemetryRing<Int>(capacity: 0).capacity == 1)
    }

    @Test func credentialHeadersAreMasked() {
        var record = NetworkRecord(requestId: "1", url: "https://example.test/", method: "GET", timestampMs: 5)
        record.requestHeaders = [
            HTTPHeader(name: "Authorization", value: "Bearer abc"),
            HTTPHeader(name: "proxy-authorization", value: "Basic x"),
            HTTPHeader(name: "Cookie", value: "a=b"),
            HTTPHeader(name: "X-API-Key", value: "k"),
            HTTPHeader(name: "Accept", value: "*/*")
        ]
        record.responseHeaders = [HTTPHeader(name: "Set-Cookie", value: "s=1"), HTTPHeader(name: "ETag", value: "e")]
        let masked = record.masked()
        #expect(masked.requestHeaders.map(\.value) == ["[REDACTED]", "[REDACTED]", "[REDACTED]", "[REDACTED]", "*/*"])
        #expect(masked.responseHeaders.map(\.value) == ["[REDACTED]", "e"])
        #expect(masked.requestHeaders.map(\.name) == record.requestHeaders.map(\.name))
        #expect(record.requestHeaders.first?.value == "Bearer abc")
    }

    @Test func headersParseFromNameValueText() throws {
        #expect(try HTTPHeader(parsing: "X-Test: a:b ") == HTTPHeader(name: "X-Test", value: "a:b"))
        #expect(try HTTPHeader(parsing: "Empty:") == HTTPHeader(name: "Empty", value: ""))
        for bad in ["NoColon", ":value", "Bad Name:x", "X:a\nb"] {
            #expect(throws: ABError.self) { try HTTPHeader(parsing: bad) }
        }
        let sorted = HTTPHeader.sortedByName(["b": "2", "A": "1"])
        #expect(sorted.map(\.name) == ["A", "b"])
    }

    @Test func networkFiltersMatchStatusURLAndLimit() {
        let records = (1...4).map { index in
            var record = NetworkRecord(
                requestId: "\(index)", url: "https://example.test/\(index.isMultiple(of: 2) ? "api" : "page")/\(index)",
                method: "GET", timestampMs: Int64(index))
            record.status = index == 3 ? 404 : 200
            return record
        }
        #expect(NetworkFilter().apply(records).count == 4)
        #expect(NetworkFilter(status: 404).apply(records).map(\.requestId) == ["3"])
        #expect(NetworkFilter(urlContains: "/api/").apply(records).map(\.requestId) == ["2", "4"])
        #expect(NetworkFilter(limit: 2).apply(records).map(\.requestId) == ["3", "4"])
        #expect(NetworkFilter(status: 200, urlContains: "page").apply(records).map(\.requestId) == ["1"])
    }

    @Test func consoleLevelsMapCDPNamesAndParse() throws {
        #expect(ConsoleLevel(cdpName: "verbose") == .debug)
        #expect(ConsoleLevel(cdpName: "warning") == .warning)
        #expect(ConsoleLevel(cdpName: "assert") == .error)
        #expect(ConsoleLevel(cdpName: "dir") == .log)
        #expect(try ConsoleLevel(parsing: "ERROR") == .error)
        #expect(throws: ABError.self) { try ConsoleLevel(parsing: "fatal") }
        let long = ConsoleEntry(
            level: .log, source: .console, text: String(repeating: "x", count: 5000), timestampMs: 1)
        #expect(long.text.count == ConsoleEntry.maxTextLength)
    }

    @Test(arguments: [
        ("*", "https://a.test/x", true),
        ("*/api/*", "http://h.test/api/data?x=1", true),
        ("*/api/*", "http://h.test/apis", false),
        ("https://a.test/", "https://a.test/", true),
        ("https://a.test/", "https://a.test/x", false),
        ("https://*.test/*.js", "https://cdn.test/app.min.js", true),
        ("https://*.test/*.js", "https://cdn.test/app.css", false),
        ("*data", "https://h/data", true),
        ("a*b*c", "abc", true),
        ("a*b*c", "acb", false),
        ("?x=1", "?x=1", true)
    ])
    func routePatternsMatchWholeURLs(pattern: String, url: String, expected: Bool) throws {
        #expect(try RoutePattern(parsing: pattern).matches(url) == expected)
    }

    @Test func routeTablesDecideInOrderAndCountHits() throws {
        var table = RouteTable()
        let api = try table.add(try RoutePattern(parsing: "*/api/*"), action: .block)
        let all = try table.add(try RoutePattern(parsing: "*"), action: .continue)
        #expect([api.id, all.id] == ["r1", "r2"])
        #expect(table.decide("https://h/api/x")?.id == "r1")
        #expect(table.decide("https://h/page")?.id == "r2")
        #expect(table.rules.map(\.hits) == [1, 1])
        #expect(try table.remove(id: "r1").pattern.rawValue == "*/api/*")
        let missing = #expect(throws: ABError.self) { try table.remove(id: "r1") }
        #expect(missing?.code == .targetNotFound)
        #expect(table.removeAll() == 1)
        #expect(table.decide("https://h/") == nil)
        #expect(try table.add(try RoutePattern(parsing: "x"), action: .block).id == "r3")
        #expect(throws: ABError.self) { try RoutePattern(parsing: "") }
    }

    @Test func routeActionsEncodeAsTaggedObjects() throws {
        let mock = RouteAction.mock(
            MockResponse(
                status: 201, body: "{}", contentType: "application/json", headers: [HTTPHeader(name: "A", value: "b")]))
        for action in [RouteAction.block, .continue, mock] {
            let encoded = try JSONValue(encoding: action)
            #expect(encoded["kind"]?.stringValue == action.name)
            #expect(try encoded.decode(RouteAction.self) == action)
        }
        #expect(throws: (any Error).self) { try JSONValue(["kind": "mock"]).decode(RouteAction.self) }
        #expect(throws: ABError.self) { try MockResponse(status: 600).validated() }
    }

    @Test func viewportOverridesAreValidated() throws {
        #expect(try ViewportOverride(width: 390, height: 844).deviceScaleFactor == 1)
        for (width, height, scale) in [(0, 10, 1.0), (10, 10_001, 1.0), (10, 10, 0.0), (10, 10, 11.0)] {
            #expect(throws: ABError.self) {
                try ViewportOverride(width: width, height: height, deviceScaleFactor: scale)
            }
        }
        #expect(throws: ABError.self) { try EmulationState.validateUserAgent("") }
        #expect(throws: ABError.self) { try EmulationState.validateUserAgent("a\nb") }
        #expect(throws: Never.self) { try EmulationState.validateUserAgent("Agent/1.0") }
    }

    @Test func sessionEventsFilterAndRoundTrip() throws {
        #expect(try SessionEventKind.parseList("navigated, consoleAdded,") == [.navigated, .consoleAdded])
        let error = #expect(throws: ABError.self) { try SessionEventKind.parseList("navigated,bogus") }
        #expect(error?.hint?.contains("networkRecorded") == true)

        var event = SessionEvent(.navigated, session: .default, tab: .first)
        event.seq = 7
        event.timestampMs = 1_700_000_000_000
        event.url = "https://example.test/"
        #expect(SessionEventFilter().matches(event))
        #expect(SessionEventFilter(since: 6).matches(event))
        #expect(!SessionEventFilter(since: 7).matches(event))
        #expect(!SessionEventFilter(kinds: [.tabOpened]).matches(event))
        let line = try #require(String(bytes: try JSONCoding.encode(event), encoding: .utf8))
        #expect(line.contains(#""kind":"navigated""#))
        #expect(line.contains(#""tab":"t1""#))
        #expect(!line.contains("\n"))
        #expect(try JSONCoding.decode(SessionEvent.self, from: Array(line.utf8)) == event)
    }
}

private extension JSONValue {
    init(_ object: [String: JSONValue]) {
        self = .object(object)
    }
}
