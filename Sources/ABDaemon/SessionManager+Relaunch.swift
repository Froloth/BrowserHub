internal import ABChromium
public import ABCore
public import ABProtocol

/// `session relaunch` and `session resume`.
extension SessionManager {
    /// Replaces the browser of a running session with a new one on the same profile, in `headless` mode
    /// (nil keeps the current mode). Every cookie, session cookies too, and the open tabs carry over;
    /// element refs do not, as the pages are new.
    public func relaunch(_ id: SessionID, headless: Bool?) async throws(ABError) -> SessionRestoreResult {
        let entry = try await runningEntry(id, autoOpen: false)
        guard !entry.browser.isExternal else {
            throw ABError(
                .invalidArguments, "session \(id) is attached to a browser started elsewhere and cannot be relaunched",
                hint: "restart that browser yourself, then attach to it again with `froloth-browser connect`",
                details: ["session": .string(id.rawValue)])
        }
        let mode = headless ?? entry.info.browser.headless
        return try await entry.queue.enqueue { () async throws(ABError) -> SessionRestoreResult in
            try await self.replaceBrowser(id, headless: mode)
        }
    }

    /// Runs inside the session's command queue, so no other command sees the session half relaunched.
    private func replaceBrowser(_ id: SessionID, headless: Bool) async throws(ABError) -> SessionRestoreResult {
        guard let entry = sessions[id], entry.info.state == .running else { throw Self.gone(id) }
        let carried = try await BrowserCarryOver.capture(from: entry.browser)
        relaunching.insert(id)
        defer { relaunching.remove(id) }
        await entry.browser.close()
        let browser: ChromiumBrowser
        do throws(ABError) {
            browser = try await startBrowser(id, profile: entry.info.profile, headless: headless)
        } catch {
            sessions[id]?.info.state = .crashed
            throw error
        }
        guard sessions[id] != nil else {
            // The session was closed while its browser was starting.
            await browser.close()
            throw Self.gone(id)
        }
        let info = Self.info(id, profile: entry.info.profile, policy: entry.policy, browser: browser)
        sessions[id]?.browser = browser
        sessions[id]?.info = info
        announce(.sessionRelaunched, session: id, browser: browser)
        let cookies = try await carried.restoreCookies(into: browser)
        let restored = try await browser.tabs.restore(carried.plan, policy: entry.policy, timeout: .seconds(30))
        writeJournal(id, tabs: restored.tabs)
        return SessionRestoreResult(
            session: info, restored: true, tabs: restored.tabs, cookies: cookies, skipped: restored.failed)
    }

    /// Brings a session back from its journal: the recorded profile, policy, and tabs, in `headless` mode
    /// (nil means the recorded mode). A running session is left as it is unless it runs in the other mode,
    /// in which case it is relaunched.
    public func resume(_ id: SessionID, headless: Bool?) async throws(ABError) -> SessionRestoreResult {
        if sessions[id]?.info.state == .running || launching[id] != nil {
            let entry = try await runningEntry(id, autoOpen: false)
            if let headless, headless != entry.info.browser.headless {
                return try await relaunch(id, headless: headless)
            }
            return SessionRestoreResult(session: entry.info, restored: false, tabs: await openTabs(of: id))
        }
        let journal = try journal(of: id)
        let policy = journal.policy.isPermissive ? nil : try PolicyEngine(journal.policy)
        let mode = headless ?? journal.headless
        let opened = try await open(id, profile: journal.profile, policy: policy, headless: mode)
        guard opened.created else {
            return SessionRestoreResult(session: opened.session, restored: false, tabs: [])
        }
        let effectivePolicy = policy ?? .permissive
        let plan = journal.restorePlan(policy: effectivePolicy)
        // A new browser already shows one blank tab.
        guard plan.urls != ["about:blank"] else {
            return SessionRestoreResult(
                session: opened.session, restored: true, tabs: await openTabs(of: id), skipped: plan.skipped)
        }
        let budget = Duration.seconds(15)
        let restored = try await withPage(
            of: id, timeout: budget * plan.urls.count + .seconds(10)
        ) { browser, _ async throws(ABError) in
            let restored = try await browser.tabs.restore(plan, policy: effectivePolicy, timeout: budget)
            await self.writeJournal(id, tabs: restored.tabs)
            return restored
        }
        return SessionRestoreResult(
            session: opened.session, restored: true, tabs: restored.tabs, skipped: plan.skipped + restored.failed)
    }

    /// The tabs of a running session; none when they cannot be listed.
    private func openTabs(of id: SessionID) async -> [TabInfo] {
        let tabs = try? await withPage(of: id, timeout: .seconds(10)) { browser, _ async throws(ABError) in
            try await browser.tabs.list()
        }
        return tabs ?? []
    }

    private static func gone(_ id: SessionID) -> ABError {
        ABError(
            .sessionNotFound, "session \(id) closed during the relaunch", hint: "run `froloth-browser session list`",
            details: ["session": .string(id.rawValue)])
    }
}
