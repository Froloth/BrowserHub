internal import ABChromium
internal import ABCore
internal import ABProtocol

/// The control lease: who may change the session, the lease commands, and the pause at a gate.
extension Router {
    /// Commands after which the page is checked for a gate.
    private static let gateCheckedMethods: Set<RPCMethod> = [
        .pageOpen, .pageBack, .pageForward, .pageReload, .pageSnapshot, .pageClick, .pageFill, .pageType,
        .pagePress, .tabNew
    ]

    /// Commands that load a page and so wait 30 seconds by default; the others wait 10.
    private static let slowMethods: Set<RPCMethod> = [
        .pageOpen, .pageBack, .pageForward, .pageReload, .tabNew, .sessionResume, .sessionRelaunch
    ]

    static func sessionID(of request: RPCRequest) -> SessionID? {
        request.params?["session"]?.stringValue.flatMap { try? SessionID($0) }
    }

    /// How long a held-back command waits for the agent's turn: its own `timeoutMs`, or its default.
    static func leaseWait(for method: RPCMethod, _ request: RPCRequest) -> Duration {
        if let requested = request.params?["timeoutMs"]?.intValue, (1...600_000).contains(requested) {
            return .milliseconds(requested)
        }
        return slowMethods.contains(method) ? .seconds(30) : .seconds(10)
    }

    /// Applies the control lease to a command before it runs.
    ///
    /// A mutating command of a client that does not hold the lease waits while a person controls the
    /// session, up to the command's timeout, and then fails with `human_required`. A command that acts
    /// inside the page is refused at once while a gate waits for a person. The router returned for a
    /// held-back command reads the lease again when the command reaches the front of the session queue.
    func admit(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Router {
        let descriptor = CommandCatalog.descriptor(for: method)
        guard descriptor.isMutating, !CommandCatalog.leaseExemptMethods.contains(method),
            let session = Self.sessionID(of: request)
        else { return self }
        let settled = await sessions.control.settle(
            session, timeout: Self.leaseWait(for: method, request)
        ) { lease in lease.isHumanControlled }
        let actsOnPage = CommandCatalog.pageActingMethods.contains(method)
        guard settled.lease.admission(isMutating: true, actsOnPage: actsOnPage) == .proceed else {
            throw ControlLease.humanRequired(settled.lease.state, session: session)
        }
        var guarded = self
        guarded.rechecksLease = true
        return guarded
    }

    /// Looks for a gate on the page a command left behind. A gate pauses the agent: the lease asks for
    /// a person and the command fails with `human_required`, whatever it returned. Nothing is done to
    /// the gate. While a person controls the session nothing is checked.
    func pauseAtGate(after method: RPCMethod, request: RPCRequest, reply: Reply) async throws(ABError) {
        guard Self.gateCheckedMethods.contains(method), let session = Self.sessionID(of: request),
            let result = try? reply.response.get()
        else { return }
        let lease = await sessions.control.lease(of: session)
        guard !lease.isHumanControlled else { return }
        let tab = (result["tab"]?["id"] ?? result["tab"])?.stringValue.flatMap { try? TabID(parsing: $0) }
        var unguarded = self
        unguarded.rechecksLease = false
        let checked = try? await unguarded.withPage(
            of: session, tab: tab, timeout: .seconds(5)
        ) { page in
            GateCheck(tab: page.tabID, evidence: await page.gateEvidence())
        }
        // A page that could not be read says nothing: the lease stays as it is.
        guard let checked, let evidence = checked.evidence else { return }
        if let found = GateDetector.classify(evidence, tab: checked.tab) {
            if let pause = await sessions.gateFound(found, in: session) { throw pause }
        } else if lease.pendingGate != nil, method != .pageSnapshot {
            // The agent left the gate behind: the request for a person is withdrawn.
            await sessions.gateCleared(in: session)
        }
    }

    func routeControl(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .controlStatus:
            let params = try decode(ControlStatusParams.self, from: request)
            return try reply(request, try await sessions.controlStatus(of: params.session, owner: params.owner))
        case .controlRequestHuman:
            let params = try decode(ControlRequestHumanParams.self, from: request)
            return try reply(
                request, try await sessions.requestHuman(params.session, reason: params.normalizedReason()))
        case .controlTakeover:
            let params = try decode(ControlTakeoverParams.self, from: request)
            let result = try await sessions.takeOver(
                params.session, owner: params.owner ?? .cli, headed: params.headed ?? false)
            return try reply(request, result)
        case .controlHandback:
            let params = try decode(ControlHandbackParams.self, from: request)
            let force = params.force ?? false
            let owner = params.owner ?? (force ? nil : .cli)
            return try reply(request, try await sessions.handBack(params.session, owner: owner, force: force))
        case .controlWaitHumanDone:
            return try reply(request, try await waitHumanDone(try decode(ControlWaitParams.self, from: request)))
        case .pageScreencast:
            return try await routeScreencast(request)
        default:
            return try reply(request, try await humanInput(try decode(HumanInputParams.self, from: request)))
        }
    }

    /// Starts or stops the pixel stream of a tab, or reads its newest frame. The frame goes to the
    /// caller only: nothing of it is logged or posted as an event.
    private func routeScreencast(_ request: RPCRequest) async throws(ABError) -> Reply {
        let params = try decode(ScreencastParams.self, from: request).validated()
        let options = ScreencastOptions(
            maxWidth: params.maxWidth, maxHeight: params.maxHeight, quality: params.quality)
        let status = try await withPage(
            of: params.session, tab: params.tab, timeout: .seconds(10)
        ) { page async throws(ABError) in
            switch params.action {
            case .start: try await page.startScreencast(options)
            case .stop: await page.stopScreencast()
            case .frame: await page.screencastStatus()
            }
        }
        return try reply(request, Self.screencastResult(status))
    }

    static func screencastResult(_ status: ScreencastStatus) -> ScreencastResult {
        var result = ScreencastResult(tab: status.tab, active: status.active, sequence: status.sequence)
        if let frame = status.frame {
            result.imageBase64 = frame.base64
            result.pixelWidth = frame.pixelSize.width
            result.pixelHeight = frame.pixelSize.height
            result.viewportWidth = frame.viewportWidth
            result.viewportHeight = frame.viewportHeight
        }
        return result
    }

    /// Waits until the agent controls the session again. Fails with `human_required` when it does not
    /// within the timeout.
    private func waitHumanDone(_ params: ControlWaitParams) async throws(ABError) -> ControlWaitResult {
        let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(60)
        try await sessions.requireSession(params.session)
        let before = await sessions.control.settled(params.session)
        guard before.lease.state != .agentControl else {
            return ControlWaitResult(session: params.session, state: .agentControl, waited: false)
        }
        let after = await sessions.control.settle(params.session, timeout: timeout) { $0.state != .agentControl }
        guard after.lease.state == .agentControl else {
            var error = ControlLease.humanRequired(after.lease.state, session: params.session)
            error.message = "no handback within \(timeout); " + error.message
            error.retryable = true
            throw error
        }
        return ControlWaitResult(
            session: params.session, state: .agentControl, waited: true, urlChanged: after.lastURLChanged)
    }
}

/// What a page showed when it was read for a gate. Nil `evidence` means it could not be read.
private struct GateCheck: Sendable {
    var tab: TabID
    var evidence: GateEvidence?
}

// MARK: - Human input

extension Router {
    /// Runs one action of the person who holds the lease. Only its redacted summary is logged and
    /// broadcast; the typed text stays inside `Redacted` until the page receives it.
    private func humanInput(_ params: HumanInputParams) async throws(ABError) -> HumanInputResult {
        try params.validated()
        let timeout = try Self.validateTimeout(params.timeoutMs)
            ?? (Self.slowHumanActions.contains(params.action) ? .seconds(30) : .seconds(10))
        let key = try params.key.map { name throws(ABError) in try KeyPress(parsing: name) }
        try await requireLease(params)
        let policy = await sessions.policy(of: params.session)
        if let url = params.url {
            try policy.checkNavigation(to: url.rawValue)
        }
        let coordinator = sessions.control
        let outcome = try await withTabs(of: params.session, timeout: timeout) { tabs async throws(ABError) in
            // The lease may have been handed back while this action waited in the queue.
            guard await coordinator.lease(of: params.session).isHeld(by: params.owner) else {
                throw Self.leaseNotHeld(params.session)
            }
            return try await Self.perform(params, key: key, policy: policy, timeout: timeout, on: tabs)
        }
        let summary = params.redactedSummary
        await sessions.eventHub(for: params.session).post(CommandEvents.humanInput(params))
        Daemon.log("session \(params.session): \(summary)")
        await sessions.recordTabs(of: params.session)
        return HumanInputResult(
            tab: outcome.tab, url: outcome.url, generation: outcome.generation, navigated: outcome.navigated,
            summary: summary)
    }

    private static let slowHumanActions: Set<HumanAction> = [.navigate, .back, .forward, .reload]

    private func requireLease(_ params: HumanInputParams) async throws(ABError) {
        try await sessions.requireSession(params.session)
        guard await sessions.control.lease(of: params.session).isHeld(by: params.owner) else {
            throw Self.leaseNotHeld(params.session)
        }
    }

    private static func leaseNotHeld(_ session: SessionID) -> ABError {
        ABError(
            .policyBlocked, "this owner does not hold the control lease of session \(session)",
            hint: "run `froloth-browser takeover` with the same owner first",
            details: ["session": .string(session.rawValue)])
    }

    /// What a human action left behind, in the shape every action reports.
    private struct HumanOutcome: Sendable {
        var tab: String
        var url: String
        var generation: Int
        var navigated: Bool

        init(_ outcome: ActionOutcome) {
            tab = outcome.tab
            url = outcome.url
            generation = outcome.generation
            navigated = outcome.navigated
        }

        init(_ outcome: NavigationOutcome) {
            tab = outcome.tab
            url = outcome.url
            generation = outcome.generation
            navigated = outcome.navigated
        }

        init(_ info: TabInfo) {
            tab = info.id.rawValue
            url = info.url
            generation = 0
            navigated = false
        }
    }

    private static func perform(
        _ params: HumanInputParams, key: KeyPress?, policy: PolicyEngine, timeout: Duration, on tabs: BrowserTabs
    ) async throws(ABError) -> HumanOutcome {
        switch params.action {
        case .click, .fill, .type, .press, .mouseClick, .mouseScroll:
            let outcome = try await tabs.performAction(
                on: params.tab, timeout: timeout
            ) { page async throws(ABError) in
                let outcome = try await act(params, key: key, timeout: timeout, on: page)
                if outcome.navigated {
                    try await enforce(policy, after: outcome.url, on: page)
                }
                return outcome
            }
            return HumanOutcome(outcome)
        case .navigate, .back, .forward, .reload:
            let page = try await tabs.page(for: params.tab)
            let outcome = try await navigate(params, policy: policy, timeout: timeout, on: page)
            try await enforce(policy, after: outcome.url, on: page)
            return HumanOutcome(outcome)
        case .tabSwitch:
            guard let tab = params.tab else { throw ABError(.invalidArguments, "tabSwitch requires tab") }
            return HumanOutcome(try await tabs.switchTab(tab))
        }
    }

    private static func act(
        _ params: HumanInputParams, key: KeyPress?, timeout: Duration, on page: BrowserPage
    ) async throws(ABError) -> ActionOutcome {
        switch (params.action, params.target, key) {
        case (.click, let target?, _):
            return try await page.click(target: target, timeout: timeout)
        case (.fill, let target?, _):
            return try await page.fill(target: target, value: params.text?.expose() ?? "", timeout: timeout)
        case (.type, let target?, _):
            return try await page.type(target: target, text: params.text?.expose() ?? "", timeout: timeout)
        case let (.press, target, key?):
            return try await page.press(key: key, target: target, timeout: timeout)
        case (.mouseClick, _, _), (.mouseScroll, _, _):
            return try await point(params, timeout: timeout, on: page)
        default:
            throw ABError(.invalidArguments, "the human action \(params.action.rawValue) is incomplete")
        }
    }

    /// A click or a wheel turn at a viewport point of the pixel view.
    private static func point(
        _ params: HumanInputParams, timeout: Duration, on page: BrowserPage
    ) async throws(ABError) -> ActionOutcome {
        guard let x = params.x, let y = params.y else {
            throw ABError(.invalidArguments, "the human action \(params.action.rawValue) is incomplete")
        }
        if params.action == .mouseScroll, let deltaY = params.deltaY {
            return try await page.viewportScroll(x: x, y: y, deltaY: deltaY, timeout: timeout)
        }
        return try await page.viewportClick(x: x, y: y, timeout: timeout)
    }

    private static func navigate(
        _ params: HumanInputParams, policy: PolicyEngine, timeout: Duration, on page: BrowserPage
    ) async throws(ABError) -> NavigationOutcome {
        switch (params.action, params.url) {
        case (.navigate, let url?):
            return try await page.open(url, timeout: timeout)
        case (.back, _):
            try await checkHistoryEntry(policy, delta: -1, on: page)
            return try await page.back(timeout: timeout)
        case (.forward, _):
            try await checkHistoryEntry(policy, delta: 1, on: page)
            return try await page.forward(timeout: timeout)
        default:
            return try await page.reload(timeout: timeout)
        }
    }
}
