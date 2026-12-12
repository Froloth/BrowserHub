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
        .sessionNotFound: 8, .profileInUse: 8,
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
        #expect(paths.home == "/home/u/Library/Application Support/froloth-browser")
        #expect(paths.socketPath == paths.home + "/run/daemon.sock")
        #expect(paths.sessionDirectory(.default) == paths.home + "/sessions/default")
    }

    @Test func linuxUsesXDGStateHome() throws {
        let withXDG = try AppPaths.resolve(
            environment: ["XDG_STATE_HOME": "/state"], userHome: "/home/u", platform: .linux)
        #expect(withXDG.home == "/state/froloth-browser")
        let fallback = try AppPaths.resolve(environment: [:], userHome: "/home/u", platform: .linux)
        #expect(fallback.home == "/home/u/.local/state/froloth-browser")
    }

    @Test func overrides() throws {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/data/ab", "FROLOTH_BROWSER_SOCKET": "/run/ab.sock"],
            userHome: "/home/u", platform: .macOS)
        #expect(paths.home == "/data/ab")
        #expect(paths.socketPath == "/run/ab.sock")
    }

    @Test func relativeOverridesAreRejected() {
        #expect(throws: ABError.self) {
            try AppPaths.resolve(environment: ["FROLOTH_BROWSER_HOME": "relative"], userHome: "/home/u")
        }
        #expect(throws: ABError.self) {
            try AppPaths.resolve(environment: ["FROLOTH_BROWSER_SOCKET": "relative.sock"], userHome: "/home/u")
        }
    }

    @Test func socketPathLimitIsEnforcedPerPlatform() throws {
        // "/" + 98 bytes + "/run/daemon.sock" (16 bytes) = 115 bytes: too long everywhere.
        let longHome = "/" + String(repeating: "h", count: 98)
        #expect(throws: ABError.self) {
            try AppPaths.resolve(environment: ["FROLOTH_BROWSER_HOME": longHome], userHome: "/home/u", platform: .linux)
        }
        // 105 bytes: fits Linux (107), not macOS (103).
        let socket = "/" + String(repeating: "s", count: 104)
        #expect(throws: ABError.self) {
            try AppPaths.resolve(environment: ["FROLOTH_BROWSER_SOCKET": socket], userHome: "/home/u", platform: .macOS)
        }
        #expect(
            try AppPaths.resolve(environment: ["FROLOTH_BROWSER_SOCKET": socket], userHome: "/home/u", platform: .linux)
                .socketPath == socket)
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
