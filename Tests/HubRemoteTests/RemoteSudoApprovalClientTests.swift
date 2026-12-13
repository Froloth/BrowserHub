import ABRemote
import Foundation
@testable import HubRemote
import Testing

/// The RemoteSudo IPC JSON against the Wave 1B wire fixture, and the framing over a real Unix socket.
@Suite struct RemoteSudoApprovalClientTests {
    private static let fixtureDigest = String(repeating: "ab", count: 32)
    private static let fixtureLease = "25FF8833-794E-4286-9CF2-EDD69B397113"

    private static func client(id: String, path: String = "/nonexistent") throws -> RemoteSudoApprovalClient {
        let uuid = try #require(UUID(uuidString: id))
        return RemoteSudoApprovalClient(
            options: RemoteSudoSocket.Options(path: path, verifiesServer: false, timeoutSeconds: 5)
        ) { uuid }
    }

    @Test func requestsEncodeExactlyAsTheFixture() throws {
        let lines = try WireFixtures.lines()
        #expect(lines.count == 8)
        let authorize = try Self.client(id: "62BAC142-17CD-4BC7-BAB1-06383C4BA2C6")
            .authorizeRequest(digest: Self.fixtureDigest, summary: "Hand off tab 7")
        #expect(try WireFixtures.object(RemoteSudoCoding.encode(authorize)) == WireFixtures.object(lines[0]))

        let consume = try Self.client(id: "69972D61-BF9D-408F-84C5-FA149B997755")
            .consumeRequest(leaseID: Self.fixtureLease, digest: Self.fixtureDigest)
        #expect(try WireFixtures.object(RemoteSudoCoding.encode(consume)) == WireFixtures.object(lines[2]))
        // The fixture's own requests decode into the same values.
        #expect(try RemoteSudoCoding.decode(RemoteSudoRequest.self, from: lines[0]) == authorize)
        #expect(try RemoteSudoCoding.decode(RemoteSudoRequest.self, from: lines[2]) == consume)
    }

    @Test func fixtureAnswersAreVerified() throws {
        let lines = try WireFixtures.lines()
        let authorize = try RemoteSudoCoding.decode(RemoteSudoRequest.self, from: lines[0])
        let lease = try RemoteSudoApprovalClient.lease(
            from: try RemoteSudoCoding.decode(RemoteSudoResponse.self, from: lines[1]), request: authorize)
        #expect(lease.leaseID == Self.fixtureLease)
        #expect(lease.authMethod == "remote_ios_device_key")
        #expect(lease.approvedByDevice == "Test iPhone")
        #expect(lease.expiresAt == Date(timeIntervalSince1970: 1_797_133_841), "2026-12-13T03:50:41Z")

        let consume = try RemoteSudoCoding.decode(RemoteSudoRequest.self, from: lines[2])
        try RemoteSudoApprovalClient.checkConsumed(
            try RemoteSudoCoding.decode(RemoteSudoResponse.self, from: lines[3]), request: consume)

        let replay = try RemoteSudoCoding.decode(RemoteSudoRequest.self, from: lines[4])
        #expect(throws: RemoteSudoError.refused(code: "lease_exhausted", message: Self.exhausted)) {
            try RemoteSudoApprovalClient.checkConsumed(
                try RemoteSudoCoding.decode(RemoteSudoResponse.self, from: lines[5]), request: replay)
        }
        let denied = try RemoteSudoCoding.decode(RemoteSudoResponse.self, from: lines[7])
        #expect(denied.error?.error == "lease_denied" && denied.events?.isEmpty == true)
    }

    private static let exhausted = "Capability lease usage budget exhausted: 25FF8833-794E-4286-9CF2-EDD69B397113"

    @Test func mismatchedAnswersFailClosed() throws {
        let lines = try WireFixtures.lines()
        let response = try RemoteSudoCoding.decode(RemoteSudoResponse.self, from: lines[1])
        var otherID = try RemoteSudoCoding.decode(RemoteSudoRequest.self, from: lines[0])
        otherID.id = UUID().uuidString
        #expect(throws: RemoteSudoError.malformedResponse("RemoteSudo answered another request")) {
            try RemoteSudoApprovalClient.lease(from: response, request: otherID)
        }
        var otherDigest = try RemoteSudoCoding.decode(RemoteSudoRequest.self, from: lines[0])
        otherDigest.authorizeAction?.parametersDigest = String(repeating: "cd", count: 32)
        #expect(throws: RemoteSudoError.malformedResponse("RemoteSudo approved a different action")) {
            try RemoteSudoApprovalClient.lease(from: response, request: otherDigest)
        }
    }

    @Test func authorizeAndConsumeOverAUnixSocket() async throws {
        let lines = try WireFixtures.lines()
        let server = try FakeRemoteSudo(answers: [
            { try WireFixtures.answer(lines[1], to: $0) },
            { try WireFixtures.answer(lines[3], to: $0) },
            { try WireFixtures.answer(lines[5], to: $0) }
        ])
        defer { server.stop() }
        let client = RemoteSudoApprovalClient(
            options: RemoteSudoSocket.Options(path: server.path, verifiesServer: false, timeoutSeconds: 5))
        let device = TestPhone().device
        let nonce = Data(repeating: 7, count: 32)
        let expiresAt = Date(timeIntervalSince1970: 1_797_133_841)
        let lease = try await client.authorizeHandoff(
            session: "work", device: device, purpose: "remote_handoff", nonce: nonce, expiresAt: expiresAt)
        let digest = RemoteSudoApprovalDigest(
            session: "work", purpose: "remote_handoff", device: device, nonce: nonce, expiresAt: expiresAt
        ).hexDigest
        #expect(lease.parametersDigest == digest && lease.leaseID == Self.fixtureLease)
        try await client.consumeHandoff(leaseId: lease.leaseID, parametersDigest: lease.parametersDigest)
        await #expect(throws: RemoteSudoError.self) {
            try await client.consumeHandoff(leaseId: lease.leaseID, parametersDigest: lease.parametersDigest)
        }

        let sent = try server.requests.map(WireFixtures.object)
        let action = try #require(sent.first?["authorizeAction"] as? NSDictionary)
        #expect(action["parametersDigest"] as? String == digest)
        #expect(action["summary"] as? String == "Hand off BrowserHub session work to Test iPhone")
        #expect(action["requestedTTLSeconds"] as? Int == 60 && action["requestedMaxUses"] as? Int == 1)
        #expect(action["allowRemoteUnlock"] as? Bool == true && action["preferRemoteUnlock"] as? Bool == true)
        #expect((sent[1]["consumeAction"] as? NSDictionary)?["leaseId"] as? String == Self.fixtureLease)
    }

    @Test func aServerThatIsNotTheSignedRemoteSudoAppIsRefused() async throws {
        let server = try FakeRemoteSudo(answers: [{ _ in Data() }])
        defer { server.stop() }
        let client = RemoteSudoApprovalClient(
            options: RemoteSudoSocket.Options(path: server.path, verifiesServer: true, timeoutSeconds: 5))
        await #expect(throws: RemoteSudoError.untrustedServer("the socket's server is not the signed RemoteSudo app")) {
            try await client.consumeHandoff(leaseId: "x", parametersDigest: "y")
        }
        #expect(server.requests.isEmpty, "nothing is written to an untrusted server")
    }

    @Test func aMissingSocketIsUnavailable() async throws {
        let client = try Self.client(id: UUID().uuidString, path: "/tmp/hr-missing-\(UUID().uuidString.prefix(6))")
        await #expect(throws: RemoteSudoError.unavailable("RemoteSudo is not running (no socket at its path)")) {
            try await client.consumeHandoff(leaseId: "x", parametersDigest: "y")
        }
    }
}
