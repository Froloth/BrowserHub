import Foundation
import Testing
@testable import BrowserKit

/// AB-04 and AB-07: command-line and `--batch` calls follow the launcher's default, and backend routes hide cookies.
@Suite struct CommandLineArgumentsTests {
    private let required = ["BROWSERHUB_DEFAULT_BACKEND": "required"]

    @Test func aCallWithoutASelectorFollowsTheLaunchersRequiredDefault() {
        let error = #expect(throws: BrowserError.self) {
            try commandLineArguments(["action": "tabs"], backendFlag: nil, engineFlag: nil, environment: required)
        }
        #expect(error?.kind == .invalidRequest)
    }

    @Test func explicitSelectorsAndFlagsPassAndAreMarkedAsTheTerminals() throws {
        let line = try commandLineArguments(["action": "tabs", "engine": "apple_events"], backendFlag: nil, engineFlag: nil, environment: required)
        #expect(line["engine"] as? String == "apple_events")
        let flagged = try commandLineArguments(["action": "tabs"], backendFlag: "webkit", engineFlag: nil, environment: required)
        #expect(flagged["backend"] as? String == "webkit" && flagged["engine"] == nil)
        #expect(flagged["_interface"] as? String == "terminal")
        let engine = try commandLineArguments(["action": "tabs"], backendFlag: nil, engineFlag: "devtools", environment: required)
        #expect(engine["engine"] as? String == "devtools")
        let legacy = try commandLineArguments(["action": "tabs"], backendFlag: nil, engineFlag: nil, environment: [:])
        #expect(legacy["engine"] == nil && legacy["backend"] == nil, "the tool's own default (apple_events) applies")
        let chosen = try commandLineArguments(["action": "tabs"], backendFlag: nil, engineFlag: nil,
                                              environment: ["BROWSERHUB_DEFAULT_BACKEND": "chromium"])
        #expect(chosen["backend"] as? String == "chromium")
    }

    @Test func bareHeadedIsAFlagThatReachesControlTakeAsTrue() throws {
        #expect(commandLineFlags.isSuperset(of: ["read", "force", "headed"]), "browserctl reads --headed without a value")
        let take = try commandLineArguments(["action": "control", "op": "take", "headed": true], backendFlag: "chromium",
                                            engineFlag: nil, environment: [:])
        #expect(take["headed"] as? Bool == true)
        #expect(take["_interface"] as? String == "terminal")
    }

    @Test func internalKeysFromALineAreDroppedAndMalformedSelectorsRefused() throws {
        let line = try commandLineArguments(["action": "tabs", "backend": "webkit", "_arrival": "0"], backendFlag: nil, engineFlag: nil, environment: [:])
        #expect(line["_arrival"] == nil)
        #expect(throws: BrowserError.self) {
            try commandLineArguments(["action": "tabs", "engine": "devtools"], backendFlag: "webkit", engineFlag: nil, environment: [:])
        }
        #expect(throws: BrowserError.self) {
            try commandLineArguments(["action": "tabs", "backend": NSNull()], backendFlag: nil, engineFlag: nil, environment: [:])
        }
    }

    @Test func backendCookieListsHideValues() throws {
        let transport = CookieTransport()
        let names = try CDPEngine(transport).cookieNames()
        #expect(names.contains("sid domain=example.test HttpOnly Secure"))
        #expect(!names.contains("s3cret-value"))
        #expect(try CDPEngine(transport).cookies().contains("s3cret-value"), "legacy routes keep their output")
    }
}

private final class CookieTransport: CDPTransport {
    var world: IsolatedWorld?
    let appName = "Test"
    let pid: pid_t? = nil
    func cdp(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        guard method == "Network.getCookies" else { return [:] }
        return ["cookies": [["name": "sid", "value": "s3cret-value", "domain": "example.test", "httpOnly": true, "secure": true]]]
    }
    func requests() throws -> [[String: Any]] { [] }
    func tabs() throws -> String { "" }
    func nav(_ action: String, _ argument: String) throws {}
    func quit() throws {}
}
