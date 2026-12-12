import ABCore
import ABFixtureServer
import Foundation
import Testing

@testable import ABChromium

@Suite struct ChromiumModeArgumentsTests {
    private static func options(headless: Bool) -> ChromiumLaunchOptions {
        ChromiumLaunchOptions(
            executable: BrowserExecutable(path: "/bin/chrome", source: .explicit), userDataDirectory: "/tmp/profile",
            headless: headless, environment: [:])
    }

    @Test func headedLaunchesLeaveOutTheHeadlessFlag() {
        let headed = ChromiumArguments.make(Self.options(headless: false))
        let headless = ChromiumArguments.make(Self.options(headless: true))
        #expect(!headed.contains { $0.hasPrefix("--headless") })
        #expect(headless.contains("--headless=new"))
        #expect(headed == headless.filter { $0 != "--headless=new" })
        #expect(headed.last == "about:blank")
    }

    @Test func cookieParamsKeepSessionCookiesSessionOnly() throws {
        let session: JSONValue = [
            "name": "sid", "value": "v", "domain": "a.test", "path": "/", "expires": -1, "size": 4,
            "httpOnly": true, "secure": false, "session": true, "sameSite": "Lax", "priority": "Medium",
            "sourceScheme": "NonSecure", "sourcePort": 80
        ]
        let persistent: JSONValue = ["name": "p", "value": "1", "domain": "a.test", "expires": 1_900_000_000.5]
        let sessionParam = try #require(BrowserCarryOver.cookieParam(session))
        #expect(sessionParam["expires"] == nil)
        #expect(sessionParam["size"] == nil)
        #expect(sessionParam["session"] == nil)
        #expect(sessionParam["httpOnly"] == true)
        #expect(sessionParam["sourcePort"] == 80)
        #expect(try #require(BrowserCarryOver.cookieParam(persistent))["expires"] == 1_900_000_000.5)
        #expect(BrowserCarryOver.cookieParam(["value": "nameless", "domain": "a.test"]) == nil)
        #expect(BrowserCarryOver.cookieParam("not an object") == nil)
    }
}

/// Carries cookies and tabs from one real browser to a second one, as `session relaunch` does. The two
/// browsers run one after the other, never at once.
@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct SessionCarryOverIntegrationTests {
    @Test func cookiesAndTabsCarryOverToANewBrowser() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }
        let state = server.url("/state.html")
        let telemetry = server.url("/telemetry.html")
        let carried = try await TestBrowser.with { browser in
            let first = try await browser.activePage()
            _ = try await first.open(try PageURL(parsing: state))
            _ = try await first.eval(expression: "document.cookie = 'persist=1; max-age=3600; path=/'")
            _ = try await browser.tabs.newTab(url: try PageURL(parsing: telemetry))
            _ = try await browser.tabs.switchTab(first.tabID)
            return try await BrowserCarryOver.capture(from: browser)
        }
        #expect(carried.cookieCount == 2)
        #expect(carried.plan == RestorePlan(urls: [state, telemetry], activeIndex: 0))

        let blocking = try PolicyEngine(PolicyConfig(allowDomains: ["example.test"]))
        try await TestBrowser.with { browser in
            #expect(try await carried.restoreCookies(into: browser) == 2)
            let restored = try await browser.tabs.restore(carried.plan, policy: .permissive, timeout: .seconds(15))
            #expect(restored.failed.isEmpty)
            #expect(restored.tabs.map(\.url) == [state, telemetry])
            #expect(restored.tabs.map(\.active) == [true, false])
            let cookies = try await browser.activePage().cookies()
            let token = try #require(cookies.first { $0.name == "server_token" })
            #expect(token.value == "srv-secret-42")
            #expect(token.expires == nil)
            #expect(token.httpOnly)
            #expect(try #require(cookies.first { $0.name == "persist" }).expires != nil)

            let blank = RestorePlan(urls: [telemetry, "about:blank"], activeIndex: 1)
            let blocked = try await browser.tabs.restore(blank, policy: blocking, timeout: .seconds(15))
            #expect(blocked.failed == [telemetry])
            #expect(blocked.tabs.last?.active == true)
            #expect(blocked.tabs.first?.url == "about:blank")
        }
    }
}
