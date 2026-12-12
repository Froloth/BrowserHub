internal import ABChromium
internal import ABCore
internal import ABProtocol

/// Network and console inspection, request interception, emulation, and the session event log.
extension Router {
    func routeTelemetry(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture:
            return try await routeCapture(method, request)
        case .routeAdd, .routeList, .routeRemove, .routeClear:
            return try await routeInterception(method, request)
        case .emulateViewport, .emulateUserAgent, .emulateReset:
            return try await routeEmulation(method, request)
        case .networkHar, .traceStart, .traceStop, .recordStart, .recordStop, .recordStatus:
            return try await routeDiagnostics(method, request)
        default:
            return try await routeEvents(method, request)
        }
    }

    /// Posts the events a successful command caused to the session's event log.
    func publishEvents(after method: RPCMethod, request: RPCRequest, reply: Reply) async {
        guard let name = request.params?["session"]?.stringValue, let session = try? SessionID(name),
            let result = try? reply.response.get()
        else { return }
        let events = CommandEvents.events(after: method, session: session, result: result)
        guard !events.isEmpty, let hub = await sessions.existingEventHub(for: session) else { return }
        for event in events {
            hub.post(event)
        }
    }

    // MARK: - Network and console

    private func routeCapture(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .networkList:
            let params = try decode(NetworkListParams.self, from: request)
            try Self.validateLimit(params.limit)
            if let status = params.status, !(100...599).contains(status) {
                throw ABError(.invalidArguments, "status must be between 100 and 599")
            }
            let show = params.showSensitive ?? false
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                let listed = try await page.networkRecords(params.filter, showSensitive: show)
                return NetworkListResult(
                    tab: page.tabID, records: listed.records, dropped: listed.dropped, sensitiveShown: show)
            }
            return try reply(request, result)
        case .consoleList:
            let params = try decode(ConsoleListParams.self, from: request)
            try Self.validateLimit(params.limit)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                let listed = try await page.consoleEntries(level: params.level, limit: params.limit)
                return ConsoleListResult(
                    tab: page.tabID, entries: listed.entries, dropped: listed.dropped,
                    capturing: await page.isCapturingConsole)
            }
            return try reply(request, result)
        case .consoleCapture:
            let params = try decode(ConsoleCaptureParams.self, from: request)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                let changed = try await page.setConsoleCapture(params.enabled)
                return ConsoleCaptureResult(
                    tab: page.tabID, capturing: params.enabled, changed: changed,
                    detectable: params.enabled ? ["Runtime.enable"] : [])
            }
            return try reply(request, result)
        default:
            let params = try decode(PageTabParams.self, from: request)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                let cleared = method == .networkClear
                    ? try await page.clearNetworkRecords() : try await page.clearConsoleEntries()
                return TelemetryClearResult(tab: page.tabID, cleared: cleared)
            }
            return try reply(request, result)
        }
    }

    // MARK: - Interception

    private func routeInterception(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .routeAdd:
            let params = try decode(RouteAddParams.self, from: request)
            let action = try params.routeAction()
            let policy = await sessions.policy(of: params.session)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                let added = try await page.addRoute(params.pattern, action: action, policy: policy)
                return RouteListResult(tab: page.tabID, routes: try await page.routes(), changed: added)
            }
            return try reply(request, result)
        case .routeRemove:
            let params = try decode(RouteRemoveParams.self, from: request)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                let removed = try await page.removeRoute(id: params.id)
                return RouteListResult(tab: page.tabID, routes: try await page.routes(), changed: removed)
            }
            return try reply(request, result)
        case .routeList:
            let params = try decode(PageTabParams.self, from: request)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                RouteListResult(tab: page.tabID, routes: try await page.routes())
            }
            return try reply(request, result)
        default:
            let params = try decode(PageTabParams.self, from: request)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                TelemetryClearResult(tab: page.tabID, cleared: try await page.clearRoutes())
            }
            return try reply(request, result)
        }
    }

    // MARK: - Emulation

    private func routeEmulation(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .emulateViewport:
            let params = try decode(EmulateViewportParams.self, from: request)
            let viewport = try params.viewport()
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                EmulationResult(tab: page.tabID, emulation: try await page.emulateViewport(viewport))
            }
            return try reply(request, result)
        case .emulateUserAgent:
            let params = try decode(EmulateUserAgentParams.self, from: request)
            try EmulationState.validateUserAgent(params.userAgent)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                EmulationResult(tab: page.tabID, emulation: try await page.emulateUserAgent(params.userAgent))
            }
            return try reply(request, result)
        default:
            let params = try decode(PageTabParams.self, from: request)
            let result = try await withPage(of: params.session, tab: params.tab) { page async throws(ABError) in
                TelemetryClearResult(tab: page.tabID, cleared: try await page.resetEmulation())
            }
            return try reply(request, result)
        }
    }

    // MARK: - Events

    private func routeEvents(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        if method == .eventsList {
            let params = try decode(EventsListParams.self, from: request)
            let filter = try params.filter()
            try Self.validateLimit(params.limit)
            let hub = try await eventHub(params.session)
            let listed = await hub.events(filter, limit: params.limit)
            return try reply(
                request, EventsListResult(session: params.session, events: listed.events, nextSeq: listed.nextSeq))
        }
        let params = try decode(EventsSubscribeParams.self, from: request)
        let filter = try params.filter()
        if let maxEvents = params.maxEvents, maxEvents < 1 {
            throw ABError(.invalidArguments, "maxEvents must be at least 1")
        }
        let timeout = try params.timeoutMs.map { milliseconds throws(ABError) in
            guard (1...86_400_000).contains(milliseconds) else {
                throw ABError(.invalidArguments, "timeoutMs must be between 1 and 86400000")
            }
            return Duration.milliseconds(milliseconds)
        }
        let hub = try await eventHub(params.session)
        let subscription = await hub.subscribe(filter, replay: params.since != nil)
        var answer = try reply(
            request, EventsSubscribeResult(session: params.session, nextSeq: subscription.nextSeq))
        answer.stream = EventStreamPlan(
            hub: hub, subscription: subscription, maxEvents: params.maxEvents, timeout: timeout)
        return answer
    }

    private func eventHub(_ session: SessionID) async throws(ABError) -> SessionEventHub {
        guard let hub = await sessions.existingEventHub(for: session) else {
            throw ABError(
                .sessionNotFound, "no session named \(session)",
                hint: "run `froloth-browser session open` first; events exist from the first open on",
                details: ["session": .string(session.rawValue)])
        }
        return hub
    }

    // MARK: - Helpers

    private func withPage<T: Sendable>(
        of session: SessionID,
        tab: TabID?,
        _ body: @escaping @Sendable (BrowserPage) async throws(ABError) -> T
    ) async throws(ABError) -> T {
        try await withPage(of: session, tab: tab, timeout: .seconds(10), body)
    }

    private static func validateLimit(_ limit: Int?) throws(ABError) {
        guard let limit else { return }
        guard (1...500).contains(limit) else {
            throw ABError(.invalidArguments, "limit must be between 1 and 500")
        }
    }
}
