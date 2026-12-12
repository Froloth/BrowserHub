public import ABCDP
public import ABCore
public import ABSystem

/// The tab created by `BrowserTabs.newTab` and the navigation state it ended in.
public struct NewTabOutcome: Sendable, Equatable {
    public var tab: TabInfo
    public var navigated: Bool
    public var generation: Int
}

/// Owns page-target discovery, tab identifiers (`t1`, `t2`, ...), active-tab tracking,
/// and per-tab `BrowserPage` instances.
public actor BrowserTabs {
    struct Entry {
        var id: TabID
        var targetID: String
        var opener: TabID?
        var lastKnownURL: String
        var lastKnownTitle: String
        var page: BrowserPage
    }

    let connection: CDPConnection
    /// Nil when the browser was started elsewhere and attached through `ExternalBrowserAttacher`.
    let process: ChildProcess?
    let clock = ContinuousClock()
    /// The downloads of the whole browser; `download list --tab` filters them by the tab's frames.
    let downloads: BrowserDownloads
    /// Receives the console, network, and dialog signals of every tab.
    nonisolated public let signals = PageSignalRelay()

    var initialized = false
    var eventTask: Task<Void, Never>?
    var nextTabNumber = 0
    var entries: [TabID: Entry] = [:]
    var tabByTargetID: [String: TabID] = [:]
    var closingTargetIDs: Set<String> = []
    var activationHistory: [TabID] = []
    var activeTabID: TabID?

    public init(connection: CDPConnection, process: ChildProcess?) {
        self.connection = connection
        self.process = process
        self.downloads = BrowserDownloads(connection: connection)
    }

    public func stopAll() async {
        eventTask?.cancel()
        eventTask = nil
        await downloads.stop()
        let pages = entries.values.map(\.page)
        entries.removeAll()
        tabByTargetID.removeAll()
        closingTargetIDs.removeAll()
        activationHistory.removeAll()
        activeTabID = nil
        initialized = false
        for page in pages {
            await page.stopListening()
        }
    }

    public func activePage() async throws(ABError) -> BrowserPage {
        try await page(for: nil)
    }

    public func page(for tab: TabID?) async throws(ABError) -> BrowserPage {
        try await ensureInitialized()
        if entries.isEmpty {
            _ = try await createAndRegisterBlankTab(makeActive: true, deadline: clock.now + .seconds(10))
        }
        if let tab {
            if entries[tab] == nil {
                try await syncTargets()
            }
            guard let entry = entries[tab] else {
                throw Self.notFoundError(tab)
            }
            return entry.page
        }
        if let activeTabID, let entry = entries[activeTabID] {
            return entry.page
        }
        if let firstID = entries.keys.min(), let entry = entries[firstID] {
            setActive(firstID)
            return entry.page
        }
        throw ABError(.engineError, "no open tab found in browser")
    }

    public func performAction(
        on tab: TabID?,
        timeout: Duration,
        _ body: @Sendable (BrowserPage) async throws(ABError) -> ActionOutcome
    ) async throws(ABError) -> ActionOutcome {
        try await ensureInitialized()
        try await syncTargets()
        let before = Set(entries.keys)
        let targetPage = try await page(for: tab)
        let actingTabID = targetPage.tabID
        var outcome = try await body(targetPage)
        try? await syncTargets()

        let newTabs = Set(entries.keys).subtracting(before).sorted()
        let opened = newTabs.first { entries[$0]?.opener == actingTabID } ?? newTabs.first
        if let opened {
            let settleDeadline = clock.now + min(timeout, .seconds(3))
            while clock.now < settleDeadline {
                let currentURL = entries[opened]?.lastKnownURL ?? ""
                if !currentURL.isEmpty, currentURL != "about:blank" {
                    break
                }
                try? await clock.sleep(for: .milliseconds(25))
                try? await syncTargets()
            }
            outcome.openedTab = opened
        }
        return outcome
    }

    public func list() async throws(ABError) -> [TabInfo] {
        try await ensureInitialized()
        try await syncTargets()
        var result: [TabInfo] = []
        for id in entries.keys.sorted() {
            guard var entry = entries[id] else { continue }
            if let live = await entry.page.liveSummaryIfAttached() {
                Self.apply(live, to: &entry)
                entries[id] = entry
            }
            let url = entry.lastKnownURL.isEmpty ? "about:blank" : entry.lastKnownURL
            result.append(
                TabInfo(
                    id: id,
                    url: url,
                    title: entry.lastKnownTitle,
                    active: id == activeTabID,
                    opener: entry.opener
                )
            )
        }
        return result
    }

}

// MARK: - Opening, switching, and closing tabs

extension BrowserTabs {
    public func newTab(
        url: PageURL?,
        timeout: Duration = .seconds(30)
    ) async throws(ABError) -> NewTabOutcome {
        try await ensureInitialized()
        let deadline = clock.now + timeout
        let previousActive = activeTabID
        let id = try await createAndRegisterBlankTab(makeActive: false, deadline: deadline)
        guard let entry = entries[id] else {
            throw ABError(.engineError, "created tab \(id) disappeared before attaching")
        }

        do throws(ABError) {
            return try await loadNewTab(entry, url: url, timeout: timeout)
        } catch {
            throw await discardFailedNewTab(entry, previousActive: previousActive, error: error)
        }
    }

    public func switchTab(_ id: TabID) async throws(ABError) -> TabInfo {
        try await ensureInitialized()
        try await syncTargets()
        guard var entry = entries[id] else {
            throw Self.notFoundError(id)
        }
        _ = try await send(
            "Target.activateTarget",
            params: ["targetId": .string(entry.targetID)],
            deadline: clock.now + .seconds(5)
        )
        setActive(id)
        if let live = await entry.page.liveSummaryIfAttached(), !live.url.isEmpty {
            Self.apply(live, to: &entry)
            entries[id] = entry
        }
        let url = entry.lastKnownURL.isEmpty ? "about:blank" : entry.lastKnownURL
        return TabInfo(id: id, url: url, title: entry.lastKnownTitle, active: true, opener: entry.opener)
    }

    public func closeTab(_ id: TabID?) async throws(ABError) -> (closedTab: TabID, activeTab: TabID) {
        try await ensureInitialized()
        try await syncTargets()
        guard let targetTab = id ?? activeTabID, let entry = entries[targetTab] else {
            throw Self.notFoundError(id ?? TabID.first)
        }
        guard entries.count > 1 else {
            throw ABError(
                .actionFailed,
                "cannot close the last tab in a session",
                hint: "run `froloth-browser session close` to close the session",
                details: ["tab": .string(targetTab.rawValue)]
            )
        }

        try await requestClose(entry, tab: targetTab)
        entries.removeValue(forKey: targetTab)
        tabByTargetID.removeValue(forKey: entry.targetID)
        purgeFromHistory(targetTab)
        await entry.page.stopListening()

        if activeTabID == targetTab || activeTabID == nil {
            await activateFallback(forClosed: entry)
        }
        guard let remainingActive = activeTabID ?? entries.keys.min() else {
            throw ABError(.engineError, "no remaining active tab after closing \(targetTab)")
        }
        setActive(remainingActive)
        return (closedTab: targetTab, activeTab: remainingActive)
    }

    // MARK: - Tab lifecycle helpers

    private func loadNewTab(_ created: Entry, url: PageURL?, timeout: Duration) async throws(ABError) -> NewTabOutcome {
        var entry = created
        let id = entry.id
        let outcome: NewTabOutcome
        if let url, url.rawValue != "about:blank" {
            let nav = try await entry.page.open(url, timeout: timeout)
            entry.lastKnownURL = nav.url
            entry.lastKnownTitle = nav.title
            outcome = NewTabOutcome(
                tab: TabInfo(id: id, url: nav.url, title: nav.title, active: true, opener: entry.opener),
                navigated: nav.navigated,
                generation: nav.generation
            )
        } else {
            try await entry.page.ensureAttached()
            let live = await entry.page.liveSummaryIfAttached()
            let currentURL = (live?.url.isEmpty == false ? live?.url : nil) ?? "about:blank"
            let currentTitle = live?.title ?? entry.lastKnownTitle
            let generation = await entry.page.currentGeneration()
            entry.lastKnownURL = currentURL
            entry.lastKnownTitle = currentTitle
            outcome = NewTabOutcome(
                tab: TabInfo(id: id, url: currentURL, title: currentTitle, active: true, opener: entry.opener),
                navigated: false,
                generation: generation
            )
        }
        entries[id] = entry
        setActive(id)
        _ = try? await send(
            "Target.activateTarget",
            params: ["targetId": .string(entry.targetID)],
            deadline: clock.now + .seconds(5)
        )
        return outcome
    }

    /// Closes a tab whose initial load failed, restores the previous active tab, and tags the error with the tab id.
    private func discardFailedNewTab(_ entry: Entry, previousActive: TabID?, error: ABError) async -> ABError {
        closingTargetIDs.insert(entry.targetID)
        _ = try? await send(
            "Target.closeTarget",
            params: ["targetId": .string(entry.targetID)],
            deadline: clock.now + .seconds(5)
        )
        await removeTarget(entry.targetID)
        if let previousActive, entries[previousActive] != nil {
            setActive(previousActive)
        }
        var details = error.details ?? [:]
        if details["tab"] == nil {
            details["tab"] = .string(entry.id.rawValue)
        }
        return ABError(error.code, error.message, hint: error.hint, retryable: error.retryable, details: details)
    }

    private func requestClose(_ entry: Entry, tab targetTab: TabID) async throws(ABError) {
        closingTargetIDs.insert(entry.targetID)
        let closed: JSONValue
        do {
            closed = try await send(
                "Target.closeTarget",
                params: ["targetId": .string(entry.targetID)],
                deadline: clock.now + .seconds(5)
            )
        } catch {
            closingTargetIDs.remove(entry.targetID)
            throw error
        }
        if closed["success"]?.boolValue == false, entries[targetTab] != nil {
            closingTargetIDs.remove(entry.targetID)
            throw ABError(
                .actionFailed,
                "browser refused to close tab \(targetTab)",
                details: ["tab": .string(targetTab.rawValue)]
            )
        }
    }

    private func activateFallback(forClosed entry: Entry) async {
        guard let nextActive = fallbackActiveTab(forClosed: entry) else { return }
        setActive(nextActive)
        if let nextEntry = entries[nextActive] {
            _ = try? await send(
                "Target.activateTarget",
                params: ["targetId": .string(nextEntry.targetID)],
                deadline: clock.now + .seconds(5)
            )
        }
    }

    private static func apply(_ live: PageSummary, to entry: inout Entry) {
        guard !live.url.isEmpty else { return }
        if !live.title.isEmpty {
            entry.lastKnownTitle = live.title
        } else if live.url != entry.lastKnownURL {
            entry.lastKnownTitle = ""
        }
        entry.lastKnownURL = live.url
    }

}

// MARK: - Active tab bookkeeping

extension BrowserTabs {
    func setActive(_ id: TabID) {
        activationHistory.removeAll { $0 == id }
        activationHistory.append(id)
        activeTabID = id
    }

    func purgeFromHistory(_ id: TabID) {
        activationHistory.removeAll { $0 == id }
    }

    func send(
        _ method: String,
        params: JSONValue? = nil,
        deadline: ContinuousClock.Instant
    ) async throws(ABError) -> JSONValue {
        let remaining = max(clock.now.duration(to: deadline), .milliseconds(1))
        do {
            return try await withDeadline(remaining, clock: clock, what: method) { [connection] in
                try await connection.send(method, params: params)
            }
        } catch let error as ABError {
            throw error
        } catch let error as CDPError {
            switch error {
            case .connectionClosed:
                throw ABError(
                    .browserCrashed,
                    "the browser closed the debugging connection",
                    hint: "run `froloth-browser session open` to start a new browser"
                )
            case .remote(_, let message):
                throw ABError(.engineError, "\(method) failed: \(message)")
            case .malformedMessage(let reason):
                throw ABError(.engineError, "malformed CDP message for \(method): \(reason)")
            }
        } catch {
            throw ABError(.engineError, "\(method) failed: \(error)")
        }
    }

    static func notFoundError(_ tab: TabID) -> ABError {
        ABError(
            .targetNotFound,
            "no tab \(tab) in this session",
            hint: "run `froloth-browser tab list`",
            details: ["tab": .string(tab.rawValue)]
        )
    }
}
