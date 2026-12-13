public import ABChromium
public import ABCore
public import ABProtocol

/// What the `browser` tool's `automated_chrome` engine needs from the daemon. The tool call already holds the
/// session's write turn, so nothing here waits in the write queue; the control lease and the session's command
/// queue apply as for any JSON-RPC command.
extension HostedDaemon {
    /// Runs one JSON-RPC command in process, as a greeted connection without a turn holder. With `expectedEpoch` the
    /// command is refused when the control lease changed hands since that epoch, also once it is inside the queue.
    public func command(_ method: RPCMethod, _ params: [String: JSONValue]) async throws(ABError) -> JSONValue {
        try await command(method, params, expectedEpoch: nil)
    }

    public func command(
        _ method: RPCMethod, _ params: [String: JSONValue], expectedEpoch: UInt64?
    ) async throws(ABError) -> JSONValue {
        var connection = ConnectionState(greeted: true)
        let request = RPCRequest(id: 0, method: method.rawValue, params: .object(params))
        var commands = router
        if let expectedEpoch, let name = params["session"]?.stringValue, let session = try? SessionID(name) {
            try await requireEpoch(expectedEpoch, session: session)
            commands.expectedEpoch = expectedEpoch
        }
        return try await commands.respond(to: request, connection: &connection).response.get()
    }

    /// The lease of `session` now: whether a person holds or was offered it, and how often it changed hands.
    public func leaseEpoch(session: SessionID) async -> LeaseEpoch {
        let settled = await router.sessions.control.settled(session)
        return LeaseEpoch(human: settled.lease.isHumanControlled, epoch: settled.epoch)
    }

    /// Refuses when the lease of `session` changed since `expected`.
    public func requireEpoch(_ expected: UInt64, session: SessionID) async throws(ABError) {
        if await router.sessions.control.settled(session).epoch != expected { throw Self.staleIntention(session) }
    }

    /// The refusal of a write whose caller decided before control of the session changed hands.
    static func staleIntention(_ session: SessionID) -> ABError {
        ABError(
            .staleRef, "control of session \(session) changed hands while this write waited; nothing was sent",
            hint: "read the page again and decide anew")
    }

    /// Refuses a page write while a person controls `session`, as the router does before its own page writes.
    public func admitPageWrite(session: SessionID) async throws(ABError) {
        _ = try await router.admit(.pageClick, Self.request(session))
    }

    /// Runs `body` against the active tab of `session`, opening a headless session first when there is none. With
    /// `checkingLease`, the lease is checked again once the session's command queue reaches the call.
    public func withActivePage<T: Sendable>(
        session: SessionID, checkingLease: Bool, expectedEpoch: UInt64? = nil,
        _ body: @escaping @Sendable (BrowserPage) async throws(ABError) -> T
    ) async throws(ABError) -> T {
        var commands = router
        commands.rechecksLease = checkingLease
        commands.expectedEpoch = expectedEpoch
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

/// The control lease of a session as a backend route sees it.
public struct LeaseEpoch: Sendable, Equatable {
    /// True while a person holds the lease.
    public var human: Bool
    /// How many times the lease changed since the session opened.
    public var epoch: UInt64

    public init(human: Bool, epoch: UInt64) {
        (self.human, self.epoch) = (human, epoch)
    }
}
