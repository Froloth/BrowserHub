internal import ABChromium
internal import ABCore
internal import ABProtocol

/// The control lease commands: `request-human`, `takeover`, `handback`, and what gate detection does.
///
/// Taking and returning control run inside the session's command queue, so no page command of another
/// client runs between reading the page and changing the lease.
extension SessionManager {
    func controlStatus(of id: SessionID, owner: ControlOwner?) async throws(ABError) -> ControlStatusResult {
        try requireSession(id)
        let lease = await control.lease(of: id)
        var liveGate: GateInfo?
        if let owner, lease.state.isHeld(by: owner), sessions[id]?.info.state == .running {
            let coordinator = control
            liveGate = try? await withPage(of: id, timeout: .seconds(2)) { browser, _ in
                guard await coordinator.lease(of: id).isHeld(by: owner) else { return nil }
                return try? await browser.tabs.activePage().detectGate(timeout: .milliseconds(800))
            }
        }
        return ControlStatusResult(session: id, state: lease.state, heldBy: owner, liveGate: liveGate)
    }

    /// Offers control of the session to a person on behalf of the agent.
    func requestHuman(_ id: SessionID, reason: String?) async throws(ABError) -> ControlStatusResult {
        try requireSession(id)
        let changed = await control.update(id) { lease in lease.request(.agentRequested(reason)) }
        let state = await control.lease(of: id).state
        if changed {
            eventHub(for: id).post(CommandEvents.controlRequested(.agentRequested(reason), session: id))
        }
        return ControlStatusResult(session: id, state: state)
    }

    /// Gives the session to `owner`. With `headed` a headless browser is relaunched with a window first,
    /// keeping cookies and tabs.
    func takeOver(_ id: SessionID, owner: ControlOwner, headed: Bool) async throws(ABError) -> ControlTakeoverResult {
        let entry = try await runningEntry(id, autoOpen: false)
        let coordinator = control
        let changed = try await withPage(of: id, timeout: .seconds(10)) { browser, _ async throws(ABError) in
            let url = await browser.tabs.activeURL()
            return try await coordinator.update(id) { lease throws(ABError) in
                try lease.takeOver(owner: owner, preTakeoverURL: url)
            }
        }
        var relaunched = false
        if headed, entry.info.browser.headless {
            do throws(ABError) {
                _ = try await relaunch(id, headless: false)
                relaunched = true
            } catch {
                // Without the window the person asked for, the takeover did not happen.
                _ = try? await coordinator.update(id) { lease throws(ABError) in
                    try lease.release(owner: owner, force: false)
                }
                throw error
            }
        }
        if changed {
            eventHub(for: id).post(SessionEvent(.controlTaken, session: id))
        }
        let headless = sessions[id]?.info.browser.headless ?? entry.info.browser.headless
        return ControlTakeoverResult(
            session: id, state: await coordinator.lease(of: id).state.name, changed: changed,
            relaunched: relaunched, headless: headless)
    }

    /// Returns the session to the agent. The refs of every tab are cleared first, so a ref from before
    /// the takeover is `stale_ref`; the event says only whether the active tab moved.
    func handBack(
        _ id: SessionID, owner: ControlOwner?, force: Bool
    ) async throws(ABError) -> ControlHandbackResult {
        try requireSession(id)
        let coordinator = control
        // Checked on a copy first: a handback that will be refused must not clear anything.
        var probe = await coordinator.lease(of: id)
        let heldByPerson = probe.isHumanControlled
        _ = try probe.release(owner: owner, force: force)
        var cleared = 0
        var currentURL = ""
        if heldByPerson, sessions[id]?.info.state == .running {
            do throws(ABError) {
                let page = try await withPage(of: id, timeout: .seconds(10)) { browser, _ in
                    HandbackPage(cleared: await browser.tabs.clearAllRefs(), url: await browser.tabs.activeURL())
                }
                cleared = page.cleared
                currentURL = page.url
            } catch {
                // `force` is the recovery path: it must free the lease even when the browser does not answer.
                guard force else { throw error }
            }
        }
        let released = try await coordinator.release(id, owner: owner, force: force, currentURL: currentURL)
        eventHub(for: id).post(CommandEvents.controlReleased(urlChanged: released.urlChanged, session: id))
        return ControlHandbackResult(
            session: id, state: await coordinator.lease(of: id).state.name, urlChanged: released.urlChanged,
            forced: released.release.forced, clearedTabs: cleared)
    }

    /// Records a gate found on a page of the session and returns the error that pauses the agent.
    /// Returns nil when a person controls the session: a person is who a gate is for.
    func gateFound(_ gate: GateInfo, in id: SessionID) async -> ABError? {
        let outcome = await control.update(id) { lease -> GateOutcome in
            guard !lease.isHumanControlled else { return GateOutcome(state: lease.state, changed: false) }
            let changed = lease.request(.gateDetected(gate))
            return GateOutcome(state: lease.state, changed: changed)
        }
        if case .humanControl = outcome.state { return nil }
        if outcome.changed {
            eventHub(for: id).post(CommandEvents.controlRequested(.gateDetected(gate), session: id))
        }
        return GateHandoff.paused(.handoffRequested(.gateDetected(gate)), session: id)
    }

    /// Withdraws the request of a gate the agent navigated away from.
    func gateCleared(in id: SessionID) async {
        let changed = await control.update(id) { lease in lease.gateCleared() }
        if changed {
            eventHub(for: id).post(CommandEvents.controlReleased(urlChanged: true, session: id))
        }
    }

    func requireSession(_ id: SessionID) throws(ABError) {
        guard sessions[id] != nil else {
            throw ABError(
                .sessionNotFound, "no session named \(id)",
                hint: "run `browserctl open <url>` or `browserctl session open`",
                details: ["session": .string(id.rawValue)])
        }
    }
}

/// The `human_required` of a gate, with what a person runs to pass it without leaving BrowserHub.
enum GateHandoff {
    /// The two ways to take over, ready to run: in the terminal, or in BrowserHub's own Chromium window.
    static func hint(session: SessionID) -> String {
        "ask a person to pass it inside BrowserHub: `browserctl tui --session \(session)` "
            + "(in the terminal: t takes control, p shows the page, h hands back) or "
            + "`browserctl tui --session \(session) --headed` (BrowserHub's own Chromium window, same cookies "
            + "and tabs); then run `browserctl wait --for human-done`"
    }

    /// `ControlLease.humanRequired`, naming the handoff commands when a gate is what waits for a person.
    static func paused(_ state: ControlState, session: SessionID) -> ABError {
        var error = ControlLease.humanRequired(state, session: session)
        if case .handoffRequested(.gateDetected) = state { error.hint = hint(session: session) }
        return error
    }
}

private struct HandbackPage: Sendable {
    var cleared: Int
    var url: String
}

private struct GateOutcome: Sendable {
    var state: ControlState
    var changed: Bool
}
