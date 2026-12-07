import ABCore
import ABProtocol
import Foundation
import NIOPosix
import Testing

@testable import ABDaemon

/// Cookie, storage, transfer, and PDF requests the router rejects before it looks up the session.
@Suite struct StorageAndTransferRouterTests {
    private static func failure(_ method: String, _ params: JSONValue) async throws -> ABError? {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/nonexistent/froloth-browser-tests"], userHome: "/nonexistent")
        let router = Router(
            configuration: try DaemonConfiguration(paths: paths, buildID: "test-build", environment: [:]),
            sessions: SessionManager(paths: paths, environment: [:], group: .singleton),
            shutdown: ShutdownRequest())
        var greeted = false
        let hello: JSONValue = ["protocolVersion": .number(Double(ProtocolVersion.current)), "clientBuild": "test"]
        _ = await router.respond(
            to: try RPCCodec.encode(RPCRequest(id: 1, method: "hello", params: hello)), greeted: &greeted)
        let frame = try RPCCodec.encode(RPCRequest(id: 2, method: method, params: params))
        let reply = await router.respond(to: frame, greeted: &greeted)
        do {
            _ = try reply.response.get()
            return nil
        } catch {
            return error
        }
    }

    @Test func uploadPathsAreCheckedBeforeTheBrowser() async throws {
        let relative = try await Self.failure("page.upload", ["session": "s", "target": "css=#f", "files": ["a.txt"]])
        #expect(relative?.code == .invalidArguments)
        let traversal = try await Self.failure(
            "page.upload", ["session": "s", "target": "css=#f", "files": ["/tmp/../etc/passwd"]])
        #expect(traversal?.code == .policyBlocked)
        let missing = try await Self.failure(
            "page.upload", ["session": "s", "target": "css=#f", "files": ["/nonexistent/froloth-browser/file.txt"]])
        #expect(missing?.code == .invalidArguments)
        let directory = try await Self.failure(
            "page.upload", ["session": "s", "target": "css=#f", "files": [.string(NSTemporaryDirectory())]])
        #expect(directory?.message.contains("not a regular file") == true)
        let none = try await Self.failure("page.upload", ["session": "s", "target": "css=#f", "files": []])
        #expect(none?.code == .invalidArguments)
        let notAList = try await Self.failure("page.upload", ["session": "s", "target": "css=#f", "files": "/a"])
        #expect(notAList?.code == .invalidArguments)
    }

    @Test func outputPathsAreSandboxed() async throws {
        let pdf = try await Self.failure("page.pdf", ["session": "s", "outputPath": "/tmp/../x.pdf"])
        #expect(pdf?.code == .policyBlocked)
        let relativePDF = try await Self.failure("page.pdf", ["session": "s", "outputPath": "x.pdf"])
        #expect(relativePDF?.code == .invalidArguments)
        let saveAs = try await Self.failure("download.wait", ["session": "s", "saveAs": "/a/../b"])
        #expect(saveAs?.code == .policyBlocked)
        let badTimeout = try await Self.failure("download.wait", ["session": "s", "timeoutMs": 0])
        #expect(badTimeout?.code == .invalidArguments)
    }

    @Test func cookieAndStorageParamsAreChecked() async throws {
        let badName = try await Self.failure("cookie.set", ["session": "s", "name": "a b", "value": "v"])
        #expect(badName?.code == .invalidArguments)
        let badURL = try await Self.failure(
            "cookie.set", ["session": "s", "name": "a", "value": "v", "url": "ftp://x.test/"])
        #expect(badURL?.code == .invalidArguments)
        let badSameSite = try await Self.failure(
            "cookie.set", ["session": "s", "name": "a", "value": "v", "sameSite": "sometimes"])
        #expect(badSameSite?.code == .invalidArguments)
        let noKey = try await Self.failure("storage.get", ["session": "s"])
        #expect(noKey?.code == .invalidArguments)
        let noValue = try await Self.failure("storage.set", ["session": "s", "key": "k"])
        #expect(noValue?.code == .invalidArguments)
        for method in ["cookie.list", "cookie.clear", "storage.list", "download.list"] {
            let missing = try await Self.failure(method, ["session": "s"])
            #expect(missing?.code == .sessionNotFound, "\(method)")
        }
    }
}
