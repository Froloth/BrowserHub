internal import ABCore
internal import ABProtocol
internal import ABSystem

/// Turns one request frame into one response. Holds no connection state of its own.
struct Router: Sendable {
    struct Reply {
        var response: RPCResponse
        var shutdownAfterwards = false
    }

    let configuration: DaemonConfiguration
    let sessions: SessionManager
    let shutdown: ShutdownRequest

    func respond(to frame: [UInt8], greeted: inout Bool) async -> Reply {
        let request: RPCRequest
        do {
            request = try RPCCodec.decodeRequest(frame)
        } catch {
            return Reply(response: RPCResponse(id: nil, error: error))
        }
        do {
            return try await dispatch(request, greeted: &greeted)
        } catch {
            return Reply(response: RPCResponse(id: request.id, error: error))
        }
    }

    private func dispatch(_ request: RPCRequest, greeted: inout Bool) async throws(ABError) -> Reply {
        guard let method = RPCMethod(rawValue: request.method) else {
            throw ABError(.invalidArguments, "unknown method \(request.method)")
        }
        guard greeted || method == .hello else {
            throw ABError(.protocolMismatch, "the first request on a connection must be hello")
        }
        try CommandCatalog.validate(request.params, for: method)
        switch method {
        case .hello:
            let params = try decode(HelloParams.self, from: request)
            guard params.protocolVersion == ProtocolVersion.current else {
                throw ABError(
                    .protocolMismatch,
                    "client speaks protocol \(params.protocolVersion), daemon speaks \(ProtocolVersion.current)",
                    hint: "run `agent-browser daemon stop` and retry")
            }
            greeted = true
            return try reply(
                request,
                HelloResult(
                    protocolVersion: ProtocolVersion.current,
                    daemonBuild: configuration.buildID,
                    pid: CurrentProcess.pid,
                    sessionCount: await sessions.list().count))
        case .daemonStatus:
            return try reply(
                request,
                DaemonStatusResult(
                    pid: CurrentProcess.pid,
                    daemonBuild: configuration.buildID,
                    protocolVersion: ProtocolVersion.current,
                    sessions: await sessions.list()))
        case .daemonStop:
            var result = try reply(request, Acknowledgement())
            result.shutdownAfterwards = true
            return result
        case .sessionOpen:
            let params = try decode(SessionOpenParams.self, from: request)
            return try reply(request, try await sessions.open(params.session, profile: params.profile))
        case .sessionList:
            return try reply(request, SessionListResult(sessions: await sessions.list()))
        case .sessionClose:
            let params = try decode(SessionParams.self, from: request)
            try await sessions.close(params.session)
            return try reply(request, Acknowledgement())
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from request: RPCRequest) throws(ABError) -> T {
        guard let params = request.params else {
            throw ABError(.invalidArguments, "\(request.method) requires params")
        }
        do {
            return try params.decode(type)
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.invalidArguments, "invalid params for \(request.method)")
        }
    }

    private func reply(_ request: RPCRequest, _ result: some Encodable) throws(ABError) -> Reply {
        do {
            return Reply(response: RPCResponse(id: request.id, result: try JSONValue(encoding: result)))
        } catch {
            throw ABError(.internalError, "cannot encode the result of \(request.method)")
        }
    }
}
