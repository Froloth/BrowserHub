import ABCore
import ABProtocol
import NIOPosix
import Testing

@testable import ABDaemon

/// Policy and dialog requests the router rejects before any browser starts.
@Suite struct PolicyAndDialogRouterTests {
    private static func makeRouter() throws -> Router {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/nonexistent/froloth-browser-tests"], userHome: "/nonexistent")
        return Router(
            configuration: try DaemonConfiguration(paths: paths, buildID: "test-build", environment: [:]),
            sessions: SessionManager(paths: paths, environment: [:], group: .singleton),
            shutdown: ShutdownRequest())
    }

    private static func failure(
        _ router: Router, _ method: String, _ params: JSONValue
    ) async throws -> ABError? {
        var greeted = false
        let hello: JSONValue = ["protocolVersion": .number(Double(ProtocolVersion.current)), "clientBuild": "test"]
        _ = await router.respond(
            to: try RPCCodec.encode(RPCRequest(id: 1, method: "hello", params: hello)), greeted: &greeted)
        let frame = try RPCCodec.encode(RPCRequest(id: 2, method: method, params: params))
        do {
            _ = try await router.respond(to: frame, greeted: &greeted).response.get()
            return nil
        } catch {
            return error
        }
    }

    @Test func invalidPolicyRulesFailBeforeABrowserStarts() async throws {
        let router = try Self.makeRouter()
        let badPattern = try await Self.failure(
            router, "session.open", ["session": "p1", "allowDomains": ["https://example.test"]])
        #expect(badPattern?.code == .invalidArguments)
        #expect(badPattern?.message.contains("invalid domain pattern") == true)

        let notAList = try await Self.failure(router, "session.open", ["session": "p1", "denyDomains": "a.test"])
        #expect(notAList?.code == .invalidArguments)
        #expect(notAList?.message == "the parameter denyDomains of session.open must be a list of strings")

        let notABool = try await Self.failure(router, "session.open", ["session": "p1", "allowEval": "no"])
        #expect(notABool?.code == .invalidArguments)
    }

    @Test func dialogCommandsCheckParamsAndSessions() async throws {
        let router = try Self.makeRouter()
        let unknownKey = try await Self.failure(router, "dialog.dismiss", ["session": "default", "text": "x"])
        #expect(unknownKey?.code == .invalidArguments)

        let badTimeout = try await Self.failure(router, "dialog.accept", ["session": "default", "timeoutMs": 0])
        #expect(badTimeout?.code == .invalidArguments)

        for method in ["dialog.status", "dialog.accept", "dialog.dismiss"] {
            let missing = try await Self.failure(router, method, ["session": "default"])
            #expect(missing?.code == .sessionNotFound, "\(method)")
        }
    }

    @Test func aFillValueOfTheWrongShapeIsRejectedWithoutEchoingIt() async throws {
        let router = try Self.makeRouter()
        let error = try await Self.failure(
            router, "page.fill", ["session": "default", "target": "css=#pw", "value": ["hunter2"]])
        #expect(error?.code == .invalidArguments)
        #expect(error?.message.contains("hunter2") == false)
    }
}
