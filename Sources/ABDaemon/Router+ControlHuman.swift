internal import ABChromium
internal import ABCore
internal import ABProtocol

/// `control.humanInput`: the actions of the person who holds the control lease.
extension Router {
    /// Runs one action of the person who holds the lease. Only its redacted summary is logged and
    /// broadcast; the typed text stays inside `Redacted` until the page receives it.
    func humanInput(_ params: HumanInputParams) async throws(ABError) -> HumanInputResult {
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
        // A drag is many moves between a press and a release. Those two are logged and broadcast; the
        // moves between them are not, so a drag neither floods the event stream nor waits on bookkeeping.
        if params.action != .mouseDragMove {
            await sessions.eventHub(for: params.session).post(CommandEvents.humanInput(params))
            Daemon.log("session \(params.session): \(summary)")
            await sessions.recordTabs(of: params.session)
        }
        return HumanInputResult(
            tab: outcome.tab, url: outcome.url, generation: outcome.generation, navigated: outcome.navigated,
            summary: summary)
    }

    private static let slowHumanActions: Set<HumanAction> = [.navigate, .back, .forward, .reload, .tabNew]

    private func requireLease(_ params: HumanInputParams) async throws(ABError) {
        try await sessions.requireSession(params.session)
        guard await sessions.control.lease(of: params.session).isHeld(by: params.owner) else {
            throw Self.leaseNotHeld(params.session)
        }
    }

    private static func leaseNotHeld(_ session: SessionID) -> ABError {
        ABError(
            .policyBlocked, "this owner does not hold the control lease of session \(session)",
            hint: "run `browserctl takeover` with the same owner first",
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

        init(tab id: TabID) {
            tab = id.rawValue
            url = ""
            generation = 0
            navigated = false
        }
    }

    private static func perform(
        _ params: HumanInputParams, key: KeyPress?, policy: PolicyEngine, timeout: Duration, on tabs: BrowserTabs
    ) async throws(ABError) -> HumanOutcome {
        switch params.action {
        case .click, .fill, .type, .press, .mouseClick, .mouseScroll, .select, .insertText, .mouseMove, .mouseDrag,
            .mouseDown, .mouseUp:
            let outcome = try await tabs.performAction(
                on: params.tab, timeout: timeout
            ) { page async throws(ABError) in
                try await actWithinPolicy(params, key: key, policy: policy, timeout: timeout, on: page)
            }
            return HumanOutcome(outcome)
        case .mouseDragMove:
            // One step of a drag the person is making: the page gets the move at once. The tab bookkeeping
            // of `performAction` is left to the release that ends the drag.
            let page = try await tabs.page(for: params.tab)
            return HumanOutcome(
                try await actWithinPolicy(params, key: key, policy: policy, timeout: timeout, on: page))
        case .navigate, .back, .forward, .reload:
            let page = try await tabs.page(for: params.tab)
            let outcome = try await navigate(params, policy: policy, timeout: timeout, on: page)
            try await enforce(policy, after: outcome.url, on: page)
            return HumanOutcome(outcome)
        case .tabSwitch, .tabNew, .tabClose:
            return try await tabAction(params, policy: policy, timeout: timeout, on: tabs)
        }
    }

    /// Switches, opens or closes a tab. A new tab is held to the policy where it lands, as a navigation is.
    private static func tabAction(
        _ params: HumanInputParams, policy: PolicyEngine, timeout: Duration, on tabs: BrowserTabs
    ) async throws(ABError) -> HumanOutcome {
        switch params.action {
        case .tabNew:
            let opened = try await tabs.newTab(url: params.url, timeout: timeout)
            try await enforce(policy, after: opened.tab.url, on: try await tabs.page(for: opened.tab.id))
            var outcome = HumanOutcome(opened.tab)
            outcome.generation = opened.generation
            outcome.navigated = opened.navigated
            return outcome
        case .tabClose:
            let closed = try await tabs.closeTab(params.tab)
            let active = try await tabs.list().first { $0.id == closed.activeTab }
            return active.map(HumanOutcome.init) ?? HumanOutcome(tab: closed.activeTab)
        default:
            guard let tab = params.tab else { throw ABError(.invalidArguments, "tabSwitch requires tab") }
            return HumanOutcome(try await tabs.switchTab(tab))
        }
    }

    /// Runs the action and holds the page it leaves behind to the policy.
    private static func actWithinPolicy(
        _ params: HumanInputParams, key: KeyPress?, policy: PolicyEngine, timeout: Duration, on page: BrowserPage
    ) async throws(ABError) -> ActionOutcome {
        let outcome = try await act(params, key: key, timeout: timeout, on: page)
        if outcome.navigated {
            try await enforce(policy, after: outcome.url, on: page)
        }
        return outcome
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
        case (.select, let target?, _):
            return try await page.select(target: target, values: params.values ?? [], timeout: timeout)
        case (.insertText, _, _):
            return try await page.viewportInsertText(params.text?.expose() ?? "", timeout: timeout)
        case (.mouseClick, _, _), (.mouseScroll, _, _), (.mouseMove, _, _), (.mouseDrag, _, _), (.mouseDown, _, _),
            (.mouseDragMove, _, _), (.mouseUp, _, _):
            return try await point(params, timeout: timeout, on: page)
        default:
            throw incomplete(params)
        }
    }

    /// A click, a wheel turn, a move, a drag, or one phase of a held button at a viewport point of the
    /// pixel view.
    private static func point(
        _ params: HumanInputParams, timeout: Duration, on page: BrowserPage
    ) async throws(ABError) -> ActionOutcome {
        guard let x = params.x, let y = params.y else { throw incomplete(params) }
        switch params.action {
        case .mouseScroll:
            guard let deltaY = params.deltaY else { throw incomplete(params) }
            return try await page.viewportScroll(x: x, y: y, deltaY: deltaY, timeout: timeout)
        case .mouseMove:
            return try await page.viewportMove(x: x, y: y, timeout: timeout)
        case .mouseDrag:
            guard let toX = params.toX, let toY = params.toY else { throw incomplete(params) }
            return try await page.viewportDrag(fromX: x, fromY: y, toX: toX, toY: toY, timeout: timeout)
        case .mouseDown:
            return try await page.viewportPointerDown(x: x, y: y, timeout: timeout)
        case .mouseDragMove:
            return try await page.viewportPointerMove(x: x, y: y, pressed: true, timeout: timeout)
        case .mouseUp:
            return try await page.viewportPointerUp(x: x, y: y, timeout: timeout)
        default:
            return try await page.viewportClick(
                x: x, y: y, button: params.button ?? .left, clickCount: params.clickCount ?? 1, timeout: timeout)
        }
    }

    private static func incomplete(_ params: HumanInputParams) -> ABError {
        ABError(.invalidArguments, "the human action \(params.action.rawValue) is incomplete")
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
