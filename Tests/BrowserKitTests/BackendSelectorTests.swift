import Foundation
import Testing
@testable import BrowserKit

/// AB-04: the additive `backend` selector is resolved strictly, before any engine, approval or browser is consulted.
@Suite struct BackendSelectorTests {
    @Test func backendsResolveToTheirHostedRoutes() throws {
        #expect(try resolvedEngineName(["backend": "webkit"]) == "backend:webkit")
        #expect(try resolvedEngineName(["backend": "chromium"]) == "backend:chromium")
        #expect(try resolvedEngineName([:]) == "apple_events")
        #expect(try resolvedEngineName(["engine": "automated_chrome"]) == "automated_chrome")
    }

    @Test(arguments: [
        ["backend": NSNull()], ["backend": 1], ["backend": "gecko"], ["backend": "webkit", "engine": "devtools"],
        ["engine": NSNull()], ["engine": 3], ["engine": "backend:webkit"], ["engine": "Backend:chromium"],
    ] as [[String: Any]])
    func malformedSelectorsAreRefused(args: [String: Any]) {
        let error = #expect(throws: BrowserError.self) { try resolvedEngineName(args) }
        #expect(error?.kind == .invalidRequest)
    }

    @Test func malformedSelectorsReachNoEngine() throws {
        let tool = BrowserTool(devTools: DevToolsEngines(home: BrowserHome(folder: URL(fileURLWithPath: "/nonexistent"))))
        for args in [["action": "tabs", "engine": "backend:webkit"], ["action": "tabs", "backend": NSNull()]] as [[String: Any]] {
            let error = #expect(throws: BrowserError.self) { try tool.call(args) }
            #expect(error?.kind == .invalidRequest)
        }
    }

    @Test func aLauncherDefaultAppliesOnlyWithoutASelector() throws {
        let env = ["BROWSERHUB_DEFAULT_BACKEND": "chromium"]
        #expect(try applyingDefaultBackend(["action": "tabs"], environment: env)["backend"] as? String == "chromium")
        #expect(try applyingDefaultBackend(["action": "tabs", "engine": "devtools"], environment: env)["backend"] == nil)
        #expect(try applyingDefaultBackend(["action": "tabs"], environment: [:])["backend"] == nil)
        #expect(throws: BrowserError.self) {
            try applyingDefaultBackend(["action": "tabs"], environment: ["BROWSERHUB_DEFAULT_BACKEND": "required"])
        }
        #expect(throws: BrowserError.self) {
            try applyingDefaultBackend(["action": "tabs"], environment: ["BROWSERHUB_DEFAULT_BACKEND": "safari"])
        }
    }

    @Test func mcpDropsInternalArgumentsAndRefusesControlChanges() {
        var seen: [String: Any] = [:]
        _ = mcpBrowserCall(["action": "page", "backend": "webkit", "_interface": "terminal", "_arrival": "9"], environment: [:]) {
            seen = $0
            return [:]
        }
        #expect(seen["_interface"] == nil && seen["_arrival"] == nil)
        #expect(seen["backend"] as? String == "webkit")
        for op in ["take", "release"] {
            var called = false
            let result = mcpBrowserCall(["action": "control", "op": op, "backend": "webkit", "_interface": "terminal"], environment: [:]) {
                called = true
                return $0
            }
            #expect(!called)
            #expect(result["isError"] as? Bool == true)
            #expect((result["structuredContent"] as? [String: Any])?["effect"] as? String == "refused")
        }
        var statusCalled = false
        _ = mcpBrowserCall(["action": "control", "backend": "webkit"], environment: [:]) { _ in
            statusCalled = true
            return [:]
        }
        #expect(statusCalled)
    }
}
