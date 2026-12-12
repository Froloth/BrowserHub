public import ABChromium
public import ABCore
public import ABProtocol

/// What the `browser` tool's `automated_chrome` engine needs from the daemon. The tool call already holds the
/// session's write turn, so nothing here waits in the write queue; the control lease and the session's command
/// queue apply as for any JSON-RPC command.
extension HostedDaemon {
    /// Runs one JSON-RPC command in process, as a greeted connection without a turn holder.
    public func command(_ method: RPCMethod, _ params: [String: JSONValue]) async throws(ABError) -> JSONValue {
        var connection = ConnectionState(greeted: true)
        let request = RPCRequest(id: 0, method: method.rawValue, params: .object(params))
        return try await router.respond(to: request, connection: &connection).response.get()
    }

    /// Refuses a page write while a person controls `session`, as the router does before its own page writes.
    public func admitPageWrite(session: SessionID) async throws(ABError) {
        _ = try await router.admit(.pageClick, Self.request(session))
    }

    /// Runs `body` against the active tab of `session`, opening a headless session first when there is none. With
    /// `checkingLease`, the lease is checked again once the session's command queue reaches the call.
    public func withActivePage<T: Sendable>(
        session: SessionID, checkingLease: Bool, _ body: @escaping @Sendable (BrowserPage) async throws(ABError) -> T
    ) async throws(ABError) -> T {
        var commands = router
        commands.rechecksLease = checkingLease
        return try await commands.withPage(of: session, tab: nil, autoOpen: true, timeout: .seconds(30), body)
    }

    /// Fails with `human_required` when a gate (a CAPTCHA or a human check) is on the page after a write, and asks
    /// for a person, as the router does after its own page writes.
    public func pauseAtGate(session: SessionID) async throws(ABError) {
        let reply = Router.Reply(response: RPCResponse(id: 0, result: .object([:])))
        try await router.pauseAtGate(after: .pageClick, request: Self.request(session), reply: reply)
    }

    private static func request(_ session: SessionID) -> RPCRequest {
        RPCRequest(id: 0, method: RPCMethod.pageClick.rawValue, params: .object(["session": .string(session.rawValue)]))
    }
}
