import ABCore
import ABProtocol
import NIOPosix
import Testing

@testable import ABDaemon

/// The router answers these requests without starting a browser.
@Suite struct RouterTests {
    private static func makeRouter() throws -> Router {
        let paths = try AppPaths.resolve(environment: ["AGENT_BROWSER_HOME": "/nonexistent/agent-browser-tests"], userHome: "/nonexistent")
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

    private static let hello: JSONValue = ["protocolVersion": .number(Double(ProtocolVersion.current)), "clientBuild": "test"]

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
        let response = try await Self.ask(router, "hello", ["protocolVersion": "1", "clientBuild": "test"], greeted: &greeted)
        #expect(Self.failure(of: response)?.code == .invalidArguments)
        #expect(!greeted)

        let other = try await Self.ask(router, "hello", ["protocolVersion": 999, "clientBuild": "test"], greeted: &greeted)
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
}
