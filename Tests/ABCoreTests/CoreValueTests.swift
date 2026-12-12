import ABCore
import Foundation
import Testing

@Suite struct JSONValueTests {
    @Test func roundTripKeepsStructure() throws {
        let value: JSONValue = [
            "id": 7, "ok": true, "name": "x", "nothing": nil, "ratio": .number(0.5), "list": [1, "two", [3]]
        ]
        let decoded = try JSONCoding.decode(JSONValue.self, from: JSONCoding.encode(value))
        #expect(decoded == value)
    }

    @Test func encodingIsDeterministic() throws {
        let value: JSONValue = ["b": 1, "a": ["z": 2.0, "y": "http://example.test/path"]]
        let text = try #require(String(bytes: try JSONCoding.encode(value), encoding: .utf8))
        #expect(text == #"{"a":{"y":"http://example.test/path","z":2},"b":1}"#)
    }

    @Test func accessors() {
        let value: JSONValue = ["count": 3, "half": .number(1.5), "flag": false, "items": ["a"]]
        #expect(value["count"]?.intValue == 3)
        #expect(value["half"]?.intValue == nil)
        #expect(value["flag"]?.boolValue == false)
        #expect(value["items"]?.arrayValue == ["a"])
        #expect(value["missing"] == nil)
        #expect(JSONValue.string("x")["count"] == nil)
    }
}

@Suite struct ErrorCodeTests {
    /// The published exit code of every error code. A new error code must be added here deliberately.
    private static let expected: [ErrorCode: Int32] = [
        .actionFailed: 1, .internalError: 1,
        .invalidArguments: 2,
        .timeout: 3,
        .staleRef: 4, .targetNotFound: 4,
        .navigationFailed: 5,
        .policyBlocked: 6,
        .humanRequired: 7,
        .sessionNotFound: 8, .profileInUse: 8, .busy: 8,
        .browserCrashed: 9, .browserNotFound: 9, .engineError: 9,
        .daemonUnreachable: 10, .protocolMismatch: 10,
        .interrupted: 130
    ]

    @Test("every error code maps to its published exit code", arguments: ErrorCode.allCases)
    func exitCode(code: ErrorCode) throws {
        let published = try #require(Self.expected[code], "no published exit code for \(code.rawValue)")
        #expect(code.exitCode.rawValue == published)
    }

    @Test func rawValuesAreSnakeCase() {
        for code in ErrorCode.allCases {
            #expect(code.rawValue.allSatisfy { $0 == "_" || ($0.isLowercase && $0.isLetter) })
        }
    }

    @Test func errorSurvivesTheWire() throws {
        let error = ABError(.staleRef, "ref is gone", hint: "run snapshot", retryable: true, details: ["ref": "@e4"])
        let decoded = try JSONCoding.decode(ABError.self, from: JSONCoding.encode(error))
        #expect(decoded == error)
    }
}

@Suite struct SessionIDTests {
    @Test(arguments: ["default", "a", "work-2", "A.b_c", String(repeating: "x", count: 64)])
    func accepts(raw: String) throws {
        #expect(try SessionID(raw).rawValue == raw)
    }

    @Test(arguments: ["", ".hidden", "a/b", "../up", "with space", "tab\t", "한글", String(repeating: "x", count: 65)])
    func rejects(raw: String) {
        #expect(throws: ABError.self) { try SessionID(raw) }
    }

    @Test func decodingValidates() {
        #expect(throws: ABError.self) {
            try JSONCoding.decode(SessionID.self, from: Array(#""../etc""#.utf8))
        }
    }
}

@Suite struct AppPathsTests {
    @Test func macOSDefault() throws {
        let paths = try AppPaths.resolve(environment: [:], userHome: "/home/u", platform: .macOS)
        #expect(paths.home == "/home/u/Library/Application Support/BrowserHub")
        #expect(paths.socketPath == paths.home + "/daemon.sock")
        #expect(paths.instanceLockPath == paths.home + "/daemon.lock")
        #expect(paths.sessionDirectory(.default) == paths.home + "/sessions/default")
    }

    @Test func linuxUsesXDGStateHome() throws {
        let withXDG = try AppPaths.resolve(
            environment: ["XDG_STATE_HOME": "/state"], userHome: "/home/u", platform: .linux)
        #expect(withXDG.home == "/state/BrowserHub")
        let fallback = try AppPaths.resolve(environment: [:], userHome: "/home/u", platform: .linux)
        #expect(fallback.home == "/home/u/.local/state/BrowserHub")
    }

    @Test func browserHubHomeOverridesTheDefault() throws {
        let paths = try AppPaths.resolve(
            environment: ["BROWSERHUB_HOME": "/data/ab"], userHome: "/home/u", platform: .macOS)
        #expect(paths.home == "/data/ab")
        #expect(paths.socketPath == "/data/ab/daemon.sock")
    }

    @Test func relativeOverridesAreRejected() {
        #expect(throws: ABError.self) {
            try AppPaths.resolve(environment: ["BROWSERHUB_HOME": "relative"], userHome: "/home/u")
        }
    }

    /// The variables of the retired froloth-browser and froloth-browserd are refused with what replaced them, never
    /// ignored and never read as aliases.
    @Test func retiredVariablesNameTheirReplacement() {
        for (name, replacement) in AppPaths.retiredEnvironment {
            do {
                _ = try AppPaths.resolve(environment: [name: "/data/ab"], userHome: "/home/u")
                Issue.record("\(name) was accepted")
            } catch {
                #expect(error.code == .invalidArguments && error.message.hasPrefix(name), "\(name)")
                #expect(error.hint == replacement)
            }
        }
        #expect(AppPaths.retiredHome(userHome: "/home/u", platform: .macOS)
            == "/home/u/Library/Application Support/froloth-browser")
    }

    /// The seven variables renamed with the command line in BH-7.4b point at their new names.
    @Test func renamedVariablesPointAtTheirNewNames() {
        let renamed = [
            "SESSION": "SESSION", "CHROME": "AUTOMATED_CHROME", "ALLOW_DOMAINS": "ALLOW_DOMAINS",
            "DENY_DOMAINS": "DENY_DOMAINS", "NO_EVAL": "NO_EVAL", "SEARCH_URL": "SEARCH_URL",
            "CFT_MANIFEST_URL": "CFT_MANIFEST_URL"
        ]
        let hints = Dictionary(uniqueKeysWithValues: AppPaths.retiredEnvironment.map { ($0.name, $0.replacement) })
        for (old, new) in renamed {
            #expect(hints["FROLOTH_BROWSER_" + old] == "set BROWSERHUB_\(new) instead", "\(old)")
        }
    }

    @Test func onlyTheDefaultHomeCopiesRetiredProfiles() {
        #expect(AppPaths.retiredHomeToCopy(environment: [:], userHome: "/home/u", platform: .macOS)
            == "/home/u/Library/Application Support/froloth-browser")
        #expect(AppPaths.retiredHomeToCopy(environment: ["BROWSERHUB_HOME": "/data/hub"], userHome: "/home/u") == nil)
    }

    @Test func socketPathLimitIsEnforcedPerPlatform() throws {
        // "/" + 92 bytes + "/daemon.sock" (12 bytes) = 105 bytes: fits Linux (107), not macOS (103).
        let home = "/" + String(repeating: "h", count: 92)
        #expect(throws: ABError.self) {
            try AppPaths.resolve(environment: ["BROWSERHUB_HOME": home], userHome: "/home/u", platform: .macOS)
        }
        #expect(
            try AppPaths.resolve(environment: ["BROWSERHUB_HOME": home], userHome: "/home/u", platform: .linux)
                .socketPath == home + "/daemon.sock")
    }
}

@Suite struct DeadlineTests {
    @Test func returnsTheResultWhenFastEnough() async throws {
        let value = try await withDeadline(.seconds(30), clock: ContinuousClock(), what: "fast") { 42 }
        #expect(value == 42)
    }

    @Test func timesOutWithATimeoutError() async {
        let error = await #expect(throws: ABError.self) {
            try await withDeadline(.milliseconds(20), clock: ContinuousClock(), what: "slow") {
                try await Task.sleep(for: .seconds(30))
            }
        }
        #expect(error?.code == .timeout)
        #expect(error?.retryable == true)
    }
}
