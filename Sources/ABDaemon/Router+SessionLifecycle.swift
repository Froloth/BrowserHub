internal import ABCore
internal import ABProtocol

/// `session resume`, `session relaunch`, and the journal writes that follow tab changes.
extension Router {
    /// Commands after which the open tabs or their URLs may differ, so the session journal is rewritten.
    static let journaledMethods: Set<RPCMethod> = [
        .pageOpen, .pageBack, .pageForward, .pageReload, .pageClick, .pageFill, .pageType, .pagePress, .pageUpload,
        .tabNew, .tabSwitch, .tabClose, .dialogAccept, .dialogDismiss
    ]

    func routeSessionLifecycle(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        if method == .sessionConnect {
            return try reply(request, try await sessions.connect(try decode(SessionConnectParams.self, from: request)))
        }
        let params = try decode(SessionModeParams.self, from: request)
        if method == .sessionResume {
            return try reply(request, try await sessions.resume(params.session, headless: params.headless))
        }
        return try reply(request, try await sessions.relaunch(params.session, headless: params.headless))
    }

    /// Rewrites the journal of the session a successful tab-changing command ran in.
    func recordJournal(after method: RPCMethod, request: RPCRequest) async {
        guard Self.journaledMethods.contains(method),
            let params = try? decode(SessionParams.self, from: request)
        else { return }
        await sessions.recordTabs(of: params.session)
    }
}
