internal import ABChromium
internal import ABCore
internal import ABProtocol
internal import ABSystem

/// Turns one request frame into one response. Holds no connection state of its own.
struct Router: Sendable {
    struct Reply {
        var response: RPCResponse
        var shutdownAfterwards = false
        /// Set by `events.subscribe`: the connection streams these events after the response.
        var stream: EventStreamPlan?
    }

    let configuration: DaemonConfiguration
    let sessions: SessionManager
    let shutdown: ShutdownRequest
    /// True on the copy of the router that runs a command the control lease holds back while a person
    /// has the session: the lease is read again when the command reaches the front of the queue.
    var rechecksLease = false
    /// Set by a backend route's write: the lease epoch when the call arrived. The command is refused, before it acts,
    /// when the lease changed hands since then (a takeover and a handback while it waited count too).
    var expectedEpoch: UInt64?
    /// The write queue between agent sessions, or nil where there is none, as in in-process tests.
    var turns: (any WriteTurns)?

    func respond(to frame: [UInt8], greeted: inout Bool) async -> Reply {
        var connection = ConnectionState(greeted: greeted)
        defer { greeted = connection.greeted }
        return await respond(to: frame, connection: &connection)
    }

    func respond(to frame: [UInt8], connection: inout ConnectionState) async -> Reply {
        let request: RPCRequest
        do {
            request = try RPCCodec.decodeRequest(frame)
        } catch {
            return Reply(response: RPCResponse(id: nil, error: error))
        }
        return await respond(to: request, connection: &connection)
    }

    /// Answers a request that was decoded already, such as one the daemon makes in process.
    func respond(to request: RPCRequest, connection: inout ConnectionState) async -> Reply {
        do {
            return try await dispatch(request, connection: &connection)
        } catch {
            return Reply(response: RPCResponse(id: request.id, error: error))
        }
    }

    private func dispatch(_ request: RPCRequest, connection: inout ConnectionState) async throws(ABError) -> Reply {
        guard let method = RPCMethod(rawValue: request.method) else {
            throw ABError(.invalidArguments, "unknown method \(request.method)")
        }
        guard connection.greeted || method == .hello else {
            throw ABError(.protocolMismatch, "the first request on a connection must be hello")
        }
        try CommandCatalog.validate(request.params, for: method)
        let admitted = try await admit(method, request)
        let turn = try await takeTurn(method, request, connection: connection)
        do {
            let reply = try await admitted.run(method, request, connection: &connection)
            await giveTurn(turn)
            return reply
        } catch {
            await giveTurn(turn)
            throw error
        }
    }

    private func run(
        _ method: RPCMethod, _ request: RPCRequest, connection: inout ConnectionState
    ) async throws(ABError) -> Reply {
        // Read before the command runs: a click that navigates leaves nothing of its target behind.
        let capture = await captureForRecording(before: method, request: request)
        let reply = try await route(method, request, connection: &connection)
        await publishEvents(after: method, request: request, reply: reply)
        await recordStep(after: method, request: request, reply: reply, capture: capture)
        await recordJournal(after: method, request: request)
        try await pauseAtGate(after: method, request: request, reply: reply)
        return reply
    }

    private func route(
        _ method: RPCMethod, _ request: RPCRequest, connection: inout ConnectionState
    ) async throws(ABError) -> Reply {
        switch method {
        case .hello:
            return try await hello(request, connection: &connection)
        case .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose:
            return try await routeDaemon(method, request)
        case .sessionResume, .sessionRelaunch, .sessionConnect:
            return try await routeSessionLifecycle(method, request)
        case .pageOpen, .pageBack, .pageForward, .pageReload:
            return try await routePageNavigation(method, request)
        case .pageClick, .pageFill, .pageType, .pagePress, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            return try await routePageAction(method, request)
        case .pageSnapshot, .pageWait, .pageEval, .pageScreenshot, .pageGet:
            return try await routePageQuery(method, request)
        case .tabList, .tabNew, .tabSwitch, .tabClose:
            return try await routeTab(method, request)
        case .dialogStatus, .dialogAccept, .dialogDismiss, .cookieList, .cookieSet, .cookieDelete, .cookieClear,
            .storageList, .storageGet, .storageSet, .storageDelete, .storageClear, .downloadList, .downloadWait,
            .pageUpload, .pagePDF:
            return try await routeBrowserState(method, request)
        case .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .networkHar, .traceStart, .traceStop, .recordStart, .recordStop, .recordStatus:
            return try await routeTelemetry(method, request)
        case .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast:
            return try await routeControl(method, request)
        }
    }

    private func hello(_ request: RPCRequest, connection: inout ConnectionState) async throws(ABError) -> Reply {
        let params = try decode(HelloParams.self, from: request)
        guard params.protocolVersion == ProtocolVersion.current else {
            throw ABError(
                .protocolMismatch,
                "client speaks protocol \(params.protocolVersion), daemon speaks \(ProtocolVersion.current)",
                hint: "run `browserctl daemon stop` and retry")
        }
        connection.greeted = true
        if let peer = connection.peer { connection.holder = Self.holder(of: params, peer: peer) }
        return try reply(
            request,
            HelloResult(
                protocolVersion: ProtocolVersion.current,
                daemonBuild: configuration.buildID,
                pid: CurrentProcess.pid,
                sessionCount: await sessions.list().count))
    }

    private func routeDaemon(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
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
            let requested = params.policy
            let policy = requested.isPermissive ? nil : try PolicyEngine(requested)
            let result = try await sessions.open(
                params.session, profile: params.profile, policy: policy, headless: params.headless)
            return try reply(request, result)
        case .sessionList:
            return try reply(request, SessionListResult(sessions: await sessions.list()))
        default:
            let params = try decode(SessionParams.self, from: request)
            try await sessions.close(params.session)
            return try reply(request, Acknowledgement())
        }
    }

    private func routeTab(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .tabList:
            let params = try decode(TabListParams.self, from: request)
            let tabs = try await withTabs(of: params.session, timeout: .seconds(10)) { tabs async throws(ABError) in
                try await tabs.list()
            }
            return try reply(request, TabListResult(tabs: tabs))
        case .tabNew:
            let params = try decode(TabNewParams.self, from: request)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(30)
            let policy = await sessions.policy(of: params.session)
            if let url = params.url {
                try policy.checkNavigation(to: url.rawValue)
            }
            let outcome = try await withTabs(of: params.session, timeout: timeout) { tabs async throws(ABError) in
                let outcome = try await tabs.newTab(url: params.url, timeout: timeout)
                try await Self.enforce(policy, after: outcome.tab.url, on: try await tabs.page(for: outcome.tab.id))
                return outcome
            }
            return try reply(
                request, TabNewResult(tab: outcome.tab, navigated: outcome.navigated, generation: outcome.generation))
        case .tabSwitch:
            let params = try decode(TabSwitchParams.self, from: request)
            let tab = try await withTabs(of: params.session, timeout: .seconds(10)) { tabs async throws(ABError) in
                try await tabs.switchTab(params.tab)
            }
            return try reply(request, TabSwitchResult(tab: tab))
        default:
            let params = try decode(TabCloseParams.self, from: request)
            let outcome = try await withTabs(of: params.session, timeout: .seconds(10)) { tabs async throws(ABError) in
                try await tabs.closeTab(params.tab)
            }
            return try reply(request, TabCloseResult(closedTab: outcome.closedTab, activeTab: outcome.activeTab))
        }
    }

    /// Runs `body` against the tabs of a session inside the session's command queue.
    func withTabs<T: Sendable>(
        of session: SessionID,
        autoOpen: Bool = false,
        timeout: Duration,
        _ body: @escaping @Sendable (BrowserTabs) async throws(ABError) -> T
    ) async throws(ABError) -> T {
        let coordinator = rechecksLease ? sessions.control : nil
        let epochs = expectedEpoch.map { ($0, sessions.control) }
        return try await sessions.withPage(
            of: session, autoOpen: autoOpen, timeout: timeout
        ) { browser, _ async throws(ABError) in
            // A person may have taken over while the command waited in the queue.
            try await coordinator?.requireAgent(session)
            if let (expected, control) = epochs, await control.settled(session).epoch != expected {
                throw HostedDaemon.staleIntention(session)
            }
            return try await body(browser.tabs)
        }
    }

    /// Runs `body` against one tab of a session, the active tab when `tab` is nil.
    func withPage<T: Sendable>(
        of session: SessionID,
        tab: TabID?,
        autoOpen: Bool = false,
        timeout: Duration,
        _ body: @escaping @Sendable (BrowserPage) async throws(ABError) -> T
    ) async throws(ABError) -> T {
        try await withTabs(of: session, autoOpen: autoOpen, timeout: timeout) { tabs async throws(ABError) in
            let page = try await tabs.page(for: tab)
            return try await body(page)
        }
    }

    static func validateTimeout(_ timeoutMs: Int?) throws(ABError) -> Duration? {
        guard let timeoutMs else { return nil }
        guard (1...600_000).contains(timeoutMs) else {
            throw ABError(.invalidArguments, "timeoutMs must be between 1 and 600000")
        }
        return .milliseconds(timeoutMs)
    }

    static func validateGeneration(_ expectedGeneration: Int?) throws(ABError) {
        guard let expectedGeneration else { return }
        guard expectedGeneration >= 1 else {
            throw ABError(.invalidArguments, "expectedGeneration must be at least 1")
        }
    }

    static func navigationResult(_ outcome: NavigationOutcome) -> PageNavigationResult {
        PageNavigationResult(
            tab: outcome.tab, url: outcome.url, title: outcome.title,
            generation: outcome.generation, navigated: outcome.navigated, dialog: outcome.dialog)
    }

    static func actionResult(_ outcome: ActionOutcome) -> ActionResult {
        ActionResult(
            tab: outcome.tab, url: outcome.url, generation: outcome.generation,
            navigated: outcome.navigated, domChanged: outcome.domChanged, snapshot: outcome.snapshot,
            openedTab: outcome.openedTab, dialog: outcome.dialog)
    }

    func decode<T: Decodable>(_ type: T.Type, from request: RPCRequest) throws(ABError) -> T {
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

    func reply(_ request: RPCRequest, _ result: some Encodable) throws(ABError) -> Reply {
        do {
            return Reply(response: RPCResponse(id: request.id, result: try JSONValue(encoding: result)))
        } catch {
            throw ABError(.internalError, "cannot encode the result of \(request.method)")
        }
    }
}
