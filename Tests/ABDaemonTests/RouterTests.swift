import ABCore
import ABProtocol
import NIOPosix
import Synchronization
import Testing

@testable import ABDaemon

/// The router answers these requests without starting a browser.
@Suite struct RouterTests {
    private static func makeRouter() throws -> Router {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/nonexistent/froloth-browser-tests"], userHome: "/nonexistent")
        return Router(
            configuration: try DaemonConfiguration(paths: paths, buildID: "test-build", environment: [:]),
            sessions: SessionManager(paths: paths, environment: [:], group: .singleton),
            shutdown: ShutdownRequest())
    }

    private static func ask(
        _ router: Router, _ method: String, _ params: JSONValue? = nil, greeted: inout Bool
    ) async throws -> RPCResponse {
        let frame = try RPCCodec.encode(RPCRequest(id: 1, method: method, params: params))
        return await router.respond(to: frame, greeted: &greeted).response
    }

    private static func failure(of response: RPCResponse) -> ABError? {
        do {
            _ = try response.get()
            return nil
        } catch {
            return error
        }
    }

    private static let hello: JSONValue = [
        "protocolVersion": .number(Double(ProtocolVersion.current)), "clientBuild": "test"
    ]

    @Test func theFirstRequestMustBeHello() async throws {
        let router = try Self.makeRouter()
        var greeted = false
        let refused = try await Self.ask(router, "session.list", greeted: &greeted)
        #expect(Self.failure(of: refused)?.code == .protocolMismatch)
        #expect(!greeted)

        let welcome = try await Self.ask(router, "hello", Self.hello, greeted: &greeted)
        #expect(greeted)
        #expect(try welcome.get().decode(HelloResult.self).daemonBuild == "test-build")

        let listed = try await Self.ask(router, "session.list", greeted: &greeted)
        #expect(try listed.get().decode(SessionListResult.self).sessions.isEmpty)
    }

    @Test func aHelloOfTheWrongShapeDoesNotOpenTheConnection() async throws {
        let router = try Self.makeRouter()
        var greeted = false
        let response = try await Self.ask(
            router, "hello", ["protocolVersion": "1", "clientBuild": "test"], greeted: &greeted)
        #expect(Self.failure(of: response)?.code == .invalidArguments)
        #expect(!greeted)

        let other = try await Self.ask(
            router, "hello", ["protocolVersion": 999, "clientBuild": "test"], greeted: &greeted)
        #expect(Self.failure(of: other)?.code == .protocolMismatch)
        #expect(!greeted)
    }

    @Test func paramsAreCheckedBeforeACommandRuns() async throws {
        let router = try Self.makeRouter()
        var greeted = false
        _ = try await Self.ask(router, "hello", Self.hello, greeted: &greeted)

        let unknownMethod = try await Self.ask(router, "session.destroy", greeted: &greeted)
        #expect(Self.failure(of: unknownMethod)?.message == "unknown method session.destroy")

        let missing = try await Self.ask(router, "session.open", greeted: &greeted)
        #expect(Self.failure(of: missing)?.message == "session.open requires the parameter session")

        let misspelled = try await Self.ask(router, "session.close", ["session": "a", "sesion": "b"], greeted: &greeted)
        #expect(Self.failure(of: misspelled)?.message == "session.close has no parameter named sesion")

        let surplus = try await Self.ask(router, "daemon.stop", ["force": true], greeted: &greeted)
        #expect(Self.failure(of: surplus)?.code == .invalidArguments)

        // The shape is right; the value breaks the rule for session names.
        let badName = try await Self.ask(router, "session.close", ["session": "../escape"], greeted: &greeted)
        #expect(Self.failure(of: badName)?.message == "invalid session id")
    }

    @Test func pageCommandsValidateParamsAndRequireExistingSessions() async throws {
        let router = try Self.makeRouter()
        var greeted = false
        _ = try await Self.ask(router, "hello", Self.hello, greeted: &greeted)

        let badTimeout = try await Self.ask(
            router, "page.open", ["session": "default", "url": "https://example.test", "timeoutMs": 0],
            greeted: &greeted)
        #expect(Self.failure(of: badTimeout)?.code == .invalidArguments)

        let badGen = try await Self.ask(
            router, "page.click", ["session": "default", "target": "@e1", "expectedGeneration": 0],
            greeted: &greeted)
        #expect(Self.failure(of: badGen)?.code == .invalidArguments)

        let badKey = try await Self.ask(
            router, "page.press", ["session": "default", "key": "BogusKey"],
            greeted: &greeted)
        #expect(Self.failure(of: badKey)?.code == .invalidArguments)

        let emptyWait = try await Self.ask(
            router, "page.wait", ["session": "default"],
            greeted: &greeted)
        #expect(Self.failure(of: emptyWait)?.code == .invalidArguments)

        let badScreenshotPath = try await Self.ask(
            router, "page.screenshot", ["session": "default", "outputPath": "relative.png"],
            greeted: &greeted)
        #expect(Self.failure(of: badScreenshotPath)?.code == .invalidArguments)

        let badPageTab = try await Self.ask(
            router, "page.snapshot", ["session": "default", "tab": "t0"],
            greeted: &greeted)
        #expect(Self.failure(of: badPageTab)?.code == .invalidArguments)

        let badSwitchTab = try await Self.ask(
            router, "tab.switch", ["session": "default", "tab": "t0"],
            greeted: &greeted)
        #expect(Self.failure(of: badSwitchTab)?.code == .invalidArguments)

        let missingTabSession = try await Self.ask(
            router, "tab.list", ["session": "default"],
            greeted: &greeted)
        #expect(Self.failure(of: missingTabSession)?.code == .sessionNotFound)

        let missingNewTabSession = try await Self.ask(
            router, "tab.new", ["session": "default"],
            greeted: &greeted)
        #expect(Self.failure(of: missingNewTabSession)?.code == .sessionNotFound)

        let missingSession = try await Self.ask(
            router, "page.snapshot", ["session": "default"],
            greeted: &greeted)
        #expect(Self.failure(of: missingSession)?.code == .sessionNotFound)
    }

    @Test func sessionCommandQueueSerializesConcurrentWorkInFIFOOrder() async throws {
        final class Probe: Sendable {
            let trace = Mutex<[String]>([])
            let firstStarted = Mutex(false)
        }
        let queue = SessionCommandQueue()
        let probe = Probe()

        let first = Task { @Sendable in
            try await queue.enqueue {
                probe.trace.withLock { $0.append("start-1") }
                probe.firstStarted.withLock { $0 = true }
                try? await Task.sleep(for: .milliseconds(50))
                probe.trace.withLock { $0.append("end-1") }
                return 1
            }
        }
        while !probe.firstStarted.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(2))
        }
        let second = Task { @Sendable in
            try await queue.enqueue {
                probe.trace.withLock { $0.append("start-2") }
                try? await Task.sleep(for: .milliseconds(10))
                probe.trace.withLock { $0.append("end-2") }
                return 2
            }
        }

        #expect(try await first.value == 1)
        #expect(try await second.value == 2)
        #expect(probe.trace.withLock { $0 } == ["start-1", "end-1", "start-2", "end-2"])
        await queue.finish()
    }
}
