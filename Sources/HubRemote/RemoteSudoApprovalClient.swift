internal import ABRemote
internal import Foundation

enum RemoteSudoError: Error, Equatable, CustomStringConvertible {
    case unavailable(String)
    case untrustedServer(String)
    case timedOut
    /// RemoteSudo answered with an error, for example `approval_denied` or `lease_exhausted`.
    case refused(code: String, message: String)
    case malformedResponse(String)

    var description: String {
        switch self {
        case .unavailable(let reason), .untrustedServer(let reason), .malformedResponse(let reason): reason
        case .timedOut: "RemoteSudo did not answer in time"
        case let .refused(code, message): "RemoteSudo refused (\(code)): \(message)"
        }
    }
}

/// A handoff that RemoteSudo approved. It is valid once, for the digest it was issued for.
struct RemoteHandoffLease: Sendable, Equatable {
    var leaseID: String
    var authMethod: String
    var parametersDigest: String
    var expiresAt: Date
    var approvedByDevice: String?
}

/// Who approves a handoff before the phone gets control. The bridge asks ``authorizeHandoff`` first and spends
/// the lease with ``consumeHandoff`` immediately before `control.takeover`.
protocol RemoteApprovalGate: Sendable {
    func authorizeHandoff(
        session: String, device: PairedMobileDevice, purpose: String, nonce: Data, expiresAt: Date
    ) async throws -> RemoteHandoffLease

    func consumeHandoff(leaseId: String, parametersDigest: String) async throws
}

/// The ``RemoteApprovalGate`` of the RemoteSudo Mac app, over its IPC socket.
///
/// Every answer is checked before it counts: the response id must match the request, and an approval must carry
/// the handoff scope and the digest of this request. Anything else fails closed.
struct RemoteSudoApprovalClient: RemoteApprovalGate {
    static let purpose = "remote_handoff"

    var options: RemoteSudoSocket.Options
    var makeRequestID: @Sendable () -> UUID = { UUID() }

    /// The socket at `~/Library/Application Support/kc-secret/ipc.sock`.
    static func defaultSocketPath(userHome: String) -> String {
        userHome + "/Library/Application Support/kc-secret/ipc.sock"
    }

    func authorizeHandoff(
        session: String, device: PairedMobileDevice, purpose: String, nonce: Data, expiresAt: Date
    ) async throws -> RemoteHandoffLease {
        let digest = RemoteSudoApprovalDigest(
            session: session, purpose: purpose, device: device, nonce: nonce, expiresAt: expiresAt
        ).hexDigest
        let request = authorizeRequest(digest: digest, summary: Self.summary(session: session, device: device))
        return try Self.lease(from: try await exchange(request), request: request)
    }

    func consumeHandoff(leaseId: String, parametersDigest: String) async throws {
        let request = consumeRequest(leaseID: leaseId, digest: parametersDigest)
        try Self.checkConsumed(try await exchange(request), request: request)
    }

    /// What the approval prompt shows: the session and the phone, never page content.
    static func summary(session: String, device: PairedMobileDevice) -> String {
        "Hand off BrowserHub session \(session) to \(device.name)"
    }

    func authorizeRequest(digest: String, summary: String) -> RemoteSudoRequest {
        RemoteSudoRequest(
            id: makeRequestID().uuidString,
            method: RemoteSudoRequest.authorizeMethod,
            authorizeAction: RemoteSudoAuthorizeAction(parametersDigest: digest, summary: summary))
    }

    func consumeRequest(leaseID: String, digest: String) -> RemoteSudoRequest {
        RemoteSudoRequest(
            id: makeRequestID().uuidString,
            method: RemoteSudoRequest.consumeMethod,
            consumeAction: RemoteSudoConsumeAction(leaseId: leaseID, parametersDigest: digest))
    }

    /// The approved lease, after checking that the answer is for this request, scope and digest.
    static func lease(from response: RemoteSudoResponse, request: RemoteSudoRequest) throws -> RemoteHandoffLease {
        try checkEnvelope(response, request: request)
        guard let approved = response.actionAuthorized, let action = request.authorizeAction else {
            throw RemoteSudoError.malformedResponse("RemoteSudo approved without a lease")
        }
        guard approved.kind == action.kind, approved.subject == action.subject,
              approved.operation == action.operation, approved.remainingUses == action.requestedMaxUses,
              approved.parametersDigest == action.parametersDigest, !approved.leaseId.isEmpty
        else { throw RemoteSudoError.malformedResponse("RemoteSudo approved a different action") }
        return RemoteHandoffLease(
            leaseID: approved.leaseId, authMethod: approved.authMethod, parametersDigest: action.parametersDigest,
            expiresAt: approved.expiresAt, approvedByDevice: approved.approvedByDevice)
    }

    /// Passes only when the lease was spent by this request and has no use left.
    static func checkConsumed(_ response: RemoteSudoResponse, request: RemoteSudoRequest) throws {
        try checkEnvelope(response, request: request)
        guard let consumed = response.actionConsumed, consumed.leaseId == request.consumeAction?.leaseId,
              consumed.remainingUses == 0
        else { throw RemoteSudoError.malformedResponse("RemoteSudo did not spend the lease") }
    }

    private static func checkEnvelope(_ response: RemoteSudoResponse, request: RemoteSudoRequest) throws {
        guard response.id.caseInsensitiveCompare(request.id) == .orderedSame else {
            throw RemoteSudoError.malformedResponse("RemoteSudo answered another request")
        }
        guard response.ok else {
            let body = response.error
            throw RemoteSudoError.refused(
                code: body?.error ?? "refused", message: body?.message ?? "RemoteSudo refused the request")
        }
    }

    private func exchange(_ request: RemoteSudoRequest) async throws -> RemoteSudoResponse {
        let payload = try RemoteSudoCoding.encode(request)
        let socketOptions = options
        let data = try await withCheckedThrowingContinuation { continuation in
            // The answer waits for a person, so the blocking socket runs off the cooperative pool.
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { () throws(RemoteSudoError) in
                    try RemoteSudoSocket.roundTrip(payload, options: socketOptions)
                })
            }
        }
        do {
            return try RemoteSudoCoding.decode(RemoteSudoResponse.self, from: data)
        } catch {
            throw RemoteSudoError.malformedResponse("RemoteSudo sent JSON this version cannot read")
        }
    }
}
