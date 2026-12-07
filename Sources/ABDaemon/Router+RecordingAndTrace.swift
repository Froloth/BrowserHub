internal import ABCore
internal import ABProtocol

/// Action recording, HAR 1.2 export, and Chromium tracing routes. Implemented in M4.1.
extension Router {
    func routeDiagnostics(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        _ = request
        await Task.yield()
        throw ABError(.internalError, "\(method.rawValue) is not implemented")
    }

    func recordStep(after method: RPCMethod, request: RPCRequest, reply: Reply) async {
        _ = (method, request, reply)
        await Task.yield()
    }
}
