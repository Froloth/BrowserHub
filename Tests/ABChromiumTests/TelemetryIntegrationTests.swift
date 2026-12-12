import ABChromium
import ABCore
import ABFixtureServer
import Foundation
import Synchronization
import Testing

@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct TelemetryIntegrationTests {
    @Test func requestsAreRecordedWithCredentialHeadersRedacted() async throws {
        let signals = SignalLog()
        try await withPage("/telemetry.html", signals: signals) { page, _ in
            _ = try await page.click(target: .css("#fetch"))
            _ = try await page.wait(spec: WaitSpec(text: "200 {"), timeout: .seconds(10))
            let api = try await Self.finishedRecord(of: page, containing: "/api/data")
            #expect(api.method == "GET")
            #expect(api.status == 200)
            #expect(api.mimeType == "application/json")
            #expect(api.resourceType == "Fetch")
            #expect(api.tab == page.tabID)
            #expect(Self.header("authorization", in: api.requestHeaders) == Redacted<String>.placeholder)
            #expect(Self.header("x-api-key", in: api.requestHeaders) == Redacted<String>.placeholder)
            #expect(Self.header("x-trace", in: api.requestHeaders) == "visible")
            #expect(Self.header("x-server", in: api.responseHeaders) == "fixture")
            #expect(Self.header("set-cookie", in: api.responseHeaders) == Redacted<String>.placeholder)

            let shown = try await page.networkRecords(NetworkFilter(urlContains: "/api/data"), showSensitive: true)
            let raw = try #require(shown.records.last)
            #expect(Self.header("authorization", in: raw.requestHeaders) == "Bearer secret-token-123")
            #expect(Self.header("set-cookie", in: raw.responseHeaders)?.contains("sess-789") == true)

            let documents = try await page.networkRecords(NetworkFilter(status: 200, urlContains: "telemetry.html"))
            #expect(documents.records.map(\.resourceType) == ["Document"])
            #expect(try await page.networkRecords(NetworkFilter(status: 404, urlContains: "/api/")).records.isEmpty)
            #expect(try await page.clearNetworkRecords() >= 2)
            #expect(try await page.networkRecords(NetworkFilter()).records.isEmpty)
        }
        let reported = signals.all.compactMap { signal -> NetworkRecord? in
            guard case .network(let record) = signal, record.url.contains("/api/data") else { return nil }
            return record
        }
        #expect(reported.count == 1)
        #expect(reported.first.map { Self.header("authorization", in: $0.requestHeaders) } == "[REDACTED]")
    }

    @Test func consoleMessagesAndExceptionsAreRecorded() async throws {
        try await withPage("/telemetry.html", signals: nil) { page, _ in
            // Capture is off by default; turning it on reports the messages the page logged before.
            #expect(try await page.setConsoleCapture(true))
            _ = try await page.click(target: .css("#fetch"))
            _ = try await page.click(target: .css("#boom"))
            let entries = try await Self.consoleEntries(of: page, atLeast: 4)
            let texts = entries.map { "\($0.level.rawValue):\($0.source.rawValue):\($0.text)" }
            #expect(texts.contains("log:console:telemetry ready 42"), "\(texts)")
            #expect(texts.contains("warning:console:careful"), "\(texts)")
            #expect(texts.contains("error:console:loaded 200"), "\(texts)")
            #expect(texts.contains { $0.hasPrefix("error:exception:") && $0.contains("boom from button") }, "\(texts)")
            let ready = try #require(entries.first { $0.text == "telemetry ready 42" })
            #expect(ready.url?.hasSuffix("/telemetry.html") == true)
            #expect(ready.lineNumber != nil)

            let warnings = try await page.consoleEntries(level: .warning, limit: nil).entries
            #expect(warnings.map(\.text) == ["careful"])
            #expect(try await page.consoleEntries(level: nil, limit: 1).entries.count == 1)
            #expect(try await page.clearConsoleEntries() == entries.count)
            #expect(try await page.consoleEntries(level: nil, limit: nil).entries.isEmpty)
        }
    }

    @Test func routesMockBlockAndContinueRequests() async throws {
        try await withPage("/telemetry.html", signals: nil) { page, server in
            let pattern = try RoutePattern(parsing: "*/api/data*")
            let fetchScript = "fetch('/api/data').then(async r => r.status + ' ' + await r.text(), () => 'blocked')"
            let mock = MockResponse(
                status: 201, body: #"{"mocked":true}"#, contentType: "application/json",
                headers: [HTTPHeader(name: "X-Mocked", value: "yes")])
            let mocked = try await page.addRoute(pattern, action: .mock(mock), policy: .permissive)
            #expect(mocked.id == "r1")
            #expect(try await page.eval(expression: fetchScript).value == .string(#"201 {"mocked":true}"#))
            let headerScript = "fetch('/api/data').then(r => r.headers.get('x-mocked'))"
            #expect(try await page.eval(expression: headerScript).value == .string("yes"))

            _ = try await page.removeRoute(id: "r1")
            _ = try await page.addRoute(pattern, action: .block, policy: .permissive)
            #expect(try await page.eval(expression: fetchScript).value == .string("blocked"))
            let failed = try await Self.finishedRecord(of: page, containing: "/api/data")
            #expect(failed.errorText?.hasPrefix("net::ERR_BLOCKED_BY_CLIENT") == true)

            _ = try await page.addRoute(try RoutePattern(parsing: "*"), action: .continue, policy: .permissive)
            #expect(try await page.routes().map(\.id) == ["r2", "r3"])
            #expect(try await page.clearRoutes() == 2)
            #expect(try await page.eval(expression: fetchScript).value == .string(#"200 {"ok":true}"#))

            // While interception is on, document requests to a blocked host fail before any route decides.
            let policy = try PolicyEngine(PolicyConfig(denyDomains: ["localhost"]))
            _ = try await page.addRoute(try RoutePattern(parsing: "*/nothing"), action: .block, policy: policy)
            let blocked = await #expect(throws: ABError.self) {
                try await page.open(try PageURL(parsing: server.url("/inner.html", host: "localhost")))
            }
            #expect(blocked?.message.contains("ERR_BLOCKED_BY_CLIENT") == true)
            _ = try await page.clearRoutes()
        }
    }

    @Test func viewportAndUserAgentAreEmulatedAndReset() async throws {
        try await withPage("/telemetry.html", signals: nil) { page, _ in
            let originalAgent = try await page.eval(expression: "navigator.userAgent").value
            let originalWidth = try #require(try await page.eval(expression: "window.innerWidth").value.intValue)
            let viewport = try ViewportOverride(width: 390, height: 844, deviceScaleFactor: 2)
            let state = try await page.emulateViewport(viewport)
            #expect(state.viewport == viewport)
            #expect(try await page.eval(expression: "window.innerWidth").value == .number(390))
            #expect(try await page.eval(expression: "window.devicePixelRatio").value == .number(2))
            let mobile = try ViewportOverride(width: 390, height: 844, deviceScaleFactor: 3, mobile: true)
            _ = try await page.emulateViewport(mobile)
            #expect(try await page.eval(expression: "screen.width").value == .number(390))
            #expect(try await page.eval(expression: "window.devicePixelRatio").value == .number(3))

            _ = try await page.emulateUserAgent("FrolothBrowserTest/1.0")
            #expect(try await page.eval(expression: "navigator.userAgent").value == .string("FrolothBrowserTest/1.0"))
            let echoed = try await page.eval(
                expression: "fetch('/api/data').then(r => r.text()).then(() => 'sent')")
            #expect(echoed.value == .string("sent"))
            let sent = try await Self.finishedRecord(of: page, containing: "/api/data")
            #expect(Self.header("user-agent", in: sent.requestHeaders) == "FrolothBrowserTest/1.0")

            #expect(try await page.resetEmulation() == 2)
            // The renderer applies the cleared override on its next frame.
            let restored = WaitSpec(predicateJS: "window.innerWidth === \(originalWidth)")
            _ = try await page.wait(spec: restored, timeout: .seconds(5))
            #expect(try await page.eval(expression: "navigator.userAgent").value == originalAgent)
            #expect(try await page.resetEmulation() == 0)
        }
    }

    // MARK: - Helpers

    private func withPage(
        _ path: String,
        signals: SignalLog?,
        _ body: @escaping @Sendable (BrowserPage, FixtureServer) async throws -> Void
    ) async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }
        try await TestBrowser.with { browser in
            if let signals {
                browser.tabs.signals.connect { _, signal in signals.append(signal) }
            }
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url(path)))
            try await body(page, server)
        }
    }

    private static func header(_ name: String, in headers: [HTTPHeader]) -> String? {
        headers.first { $0.name.lowercased() == name }?.value
    }

    /// The newest finished record whose URL contains `text`, waiting up to five seconds for it.
    private static func finishedRecord(of page: BrowserPage, containing text: String) async throws -> NetworkRecord {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while true {
            let records = try await page.networkRecords(NetworkFilter(urlContains: text)).records
            if let record = records.last, record.finished {
                return record
            }
            guard clock.now < deadline else {
                Issue.record("no finished request for \(text): \(records)")
                throw ABError(.timeout, "no finished request")
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func consoleEntries(of page: BrowserPage, atLeast count: Int) async throws -> [ConsoleEntry] {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while true {
            let entries = try await page.consoleEntries(level: nil, limit: nil).entries
            if entries.count >= count || clock.now >= deadline {
                return entries
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

/// Collects the signals a browser's tabs report.
final class SignalLog: Sendable {
    private let items = Mutex<[PageSignal]>([])

    func append(_ signal: PageSignal) {
        items.withLock { $0.append(signal) }
    }

    var all: [PageSignal] { items.withLock { $0 } }
}
