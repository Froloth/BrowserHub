public import ABCDP
public import ABCore
public import ABSystem

/// Owns page-target discovery, tab identifiers (`t1`, `t2`, ...), active-tab tracking, and per-tab `BrowserPage` instances.
public actor BrowserTabs {
    private struct Entry {
        var id: TabID
        var targetID: String
        var opener: TabID?
        var lastKnownURL: String
        var lastKnownTitle: String
        var page: BrowserPage
    }

    private let connection: CDPConnection
    private let process: ChildProcess
    private let clock = ContinuousClock()

    private var initialized = false
    private var eventTask: Task<Void, Never>?
    private var nextTabNumber = 0
    private var entries: [TabID: Entry] = [:]
    private var tabByTargetID: [String: TabID] = [:]
    private var closingTargetIDs: Set<String> = []
    private var activationHistory: [TabID] = []
    private var activeTabID: TabID?

    public init(connection: CDPConnection, process: ChildProcess) {
        self.connection = connection
        self.process = process
    }

    public func stopAll() async {
        eventTask?.cancel()
        eventTask = nil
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
        if let firstID = entries.keys.sorted().first, let entry = entries[firstID] {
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
        let opened = newTabs.first(where: { entries[$0]?.opener == actingTabID }) ?? newTabs.first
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
                if !live.url.isEmpty {
                    if !live.title.isEmpty {
                        entry.lastKnownTitle = live.title
                    } else if live.url != entry.lastKnownURL {
                        entry.lastKnownTitle = ""
                    }
                    entry.lastKnownURL = live.url
                }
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

    public func newTab(
        url: PageURL?,
        timeout: Duration = .seconds(30)
    ) async throws(ABError) -> (tab: TabInfo, navigated: Bool, generation: Int) {
        try await ensureInitialized()
        let deadline = clock.now + timeout
        let previousActive = activeTabID
        let id = try await createAndRegisterBlankTab(makeActive: false, deadline: deadline)
        guard var entry = entries[id] else {
            throw ABError(.engineError, "created tab \(id) disappeared before attaching")
        }

        do throws(ABError) {
            if let url, url.rawValue != "about:blank" {
                let nav = try await entry.page.open(url, timeout: timeout)
                entry.lastKnownURL = nav.url
                entry.lastKnownTitle = nav.title
                entries[id] = entry
                setActive(id)
                _ = try? await send(
                    "Target.activateTarget",
                    params: ["targetId": .string(entry.targetID)],
                    deadline: clock.now + .seconds(5)
                )
                return (
                    TabInfo(id: id, url: nav.url, title: nav.title, active: true, opener: entry.opener),
                    nav.navigated,
                    nav.generation
                )
            }

            try await entry.page.ensureAttached()
            let live = await entry.page.liveSummaryIfAttached()
            let currentURL = (live?.url.isEmpty == false ? live?.url : nil) ?? "about:blank"
            let currentTitle = live?.title ?? entry.lastKnownTitle
            let generation = await entry.page.currentGeneration()
            entry.lastKnownURL = currentURL
            entry.lastKnownTitle = currentTitle
            entries[id] = entry
            setActive(id)
            _ = try? await send(
                "Target.activateTarget",
                params: ["targetId": .string(entry.targetID)],
                deadline: clock.now + .seconds(5)
            )
            return (
                TabInfo(id: id, url: currentURL, title: currentTitle, active: true, opener: entry.opener),
                false,
                generation
            )
        } catch {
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
                details["tab"] = .string(id.rawValue)
            }
            throw ABError(error.code, error.message, hint: error.hint, retryable: error.retryable, details: details)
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
        if let live = await entry.page.liveSummaryIfAttached() {
            if !live.url.isEmpty {
                if !live.title.isEmpty {
                    entry.lastKnownTitle = live.title
                } else if live.url != entry.lastKnownURL {
                    entry.lastKnownTitle = ""
                }
                entry.lastKnownURL = live.url
                entries[id] = entry
            }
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
                hint: "run `agent-browser session close` to close the session",
                details: ["tab": .string(targetTab.rawValue)]
            )
        }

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

        entries.removeValue(forKey: targetTab)
        tabByTargetID.removeValue(forKey: entry.targetID)
        purgeFromHistory(targetTab)
        await entry.page.stopListening()

        if activeTabID == targetTab || activeTabID == nil {
            if let nextActive = fallbackActiveTab(forClosed: entry) {
                setActive(nextActive)
                if let nextEntry = entries[nextActive] {
                    _ = try? await send(
                        "Target.activateTarget",
                        params: ["targetId": .string(nextEntry.targetID)],
                        deadline: clock.now + .seconds(5)
                    )
                }
            }
        }
        guard let remainingActive = activeTabID ?? entries.keys.sorted().first else {
            throw ABError(.engineError, "no remaining active tab after closing \(targetTab)")
        }
        setActive(remainingActive)
        return (closedTab: targetTab, activeTab: remainingActive)
    }

    // MARK: - Private

    private func setActive(_ id: TabID) {
        activationHistory.removeAll { $0 == id }
        activationHistory.append(id)
        activeTabID = id
    }

    private func purgeFromHistory(_ id: TabID) {
        activationHistory.removeAll { $0 == id }
    }

    private func ensureInitialized() async throws(ABError) {
        if initialized {
            if let status = process.exitStatus {
                throw ABError(
                    .browserCrashed,
                    "the browser exited (\(status))",
                    hint: "run `agent-browser session open` to start a new browser"
                )
            }
            return
        }

        eventTask?.cancel()
        eventTask = nil
        let stream = await connection.events()
        let listener = Task<Void, Never> { [weak self] in
            for await event in stream {
                await self?.handleRootEvent(event)
            }
        }
        eventTask = listener

        do throws(ABError) {
            let deadline = clock.now + .seconds(10)
            _ = try await send(
                "Target.setDiscoverTargets",
                params: ["discover": true],
                deadline: deadline
            )
            try await syncTargets(deadline: deadline)
            if entries.isEmpty {
                _ = try await createAndRegisterBlankTab(makeActive: true, deadline: deadline)
            }
            if activeTabID == nil, let firstID = entries.keys.sorted().first {
                setActive(firstID)
            }
            initialized = true
        } catch {
            listener.cancel()
            eventTask = nil
            throw error
        }
    }

    private func syncTargets(deadline: ContinuousClock.Instant? = nil) async throws(ABError) {
        let effectiveDeadline = deadline ?? (clock.now + .seconds(5))
        let result = try await send("Target.getTargets", deadline: effectiveDeadline)
        guard let targetInfos = result["targetInfos"]?.arrayValue else {
            // Minimal stand-ins return an empty object without `targetInfos`; preserve existing entries.
            return
        }

        var seenTargetIDs: Set<String> = []
        var rawOpenerByTargetID: [String: String] = [:]

        for info in targetInfos {
            guard info["type"]?.stringValue == "page",
                let targetID = info["targetId"]?.stringValue,
                !closingTargetIDs.contains(targetID)
            else { continue }
            seenTargetIDs.insert(targetID)
            let url = info["url"]?.stringValue ?? ""
            let title = info["title"]?.stringValue ?? ""
            if let openerTargetID = info["openerId"]?.stringValue, !openerTargetID.isEmpty {
                rawOpenerByTargetID[targetID] = openerTargetID
            }
            _ = registerPageTarget(targetID: targetID, url: url, title: title, openerTargetID: nil)
        }

        for (targetID, openerTargetID) in rawOpenerByTargetID {
            if let tabID = tabByTargetID[targetID], let openerTab = tabByTargetID[openerTargetID] {
                entries[tabID]?.opener = openerTab
            }
        }

        let removedTargetIDs = tabByTargetID.keys.filter { !seenTargetIDs.contains($0) }
        for targetID in removedTargetIDs {
            await removeTarget(targetID)
        }
        closingTargetIDs.subtract(closingTargetIDs.subtracting(seenTargetIDs))
        if (activeTabID == nil || entries[activeTabID!] == nil), let fallback = entries.keys.sorted().first {
            setActive(fallback)
        }
    }

    private func createAndRegisterBlankTab(
        makeActive: Bool,
        deadline: ContinuousClock.Instant
    ) async throws(ABError) -> TabID {
        let created = try await send(
            "Target.createTarget",
            params: ["url": "about:blank"],
            deadline: deadline
        )
        guard let targetID = created["targetId"]?.stringValue, !targetID.isEmpty else {
            throw ABError(.engineError, "Target.createTarget did not return targetId")
        }
        let id = registerPageTarget(targetID: targetID, url: "about:blank", title: "", openerTargetID: nil)
        if makeActive || activeTabID == nil {
            setActive(id)
        }
        return id
    }

    @discardableResult
    private func registerPageTarget(
        targetID: String,
        url: String,
        title: String,
        openerTargetID: String?
    ) -> TabID {
        let openerTab = openerTargetID.flatMap { tabByTargetID[$0] }
        if let existingID = tabByTargetID[targetID], var entry = entries[existingID] {
            if !url.isEmpty {
                if !title.isEmpty {
                    entry.lastKnownTitle = title
                } else if url != entry.lastKnownURL {
                    entry.lastKnownTitle = ""
                }
                entry.lastKnownURL = url
                let page = entry.page
                Task<Void, Never> { await page.noteTargetURL(url) }
            } else if !title.isEmpty {
                entry.lastKnownTitle = title
            }
            if entry.opener == nil, let openerTab {
                entry.opener = openerTab
            }
            entries[existingID] = entry
            return existingID
        }

        nextTabNumber += 1
        let id = TabID(unchecked: nextTabNumber)
        let page = BrowserPage(tabID: id, targetID: targetID, connection: connection, process: process)
        if !url.isEmpty {
            Task<Void, Never> { await page.noteTargetURL(url) }
        }
        entries[id] = Entry(
            id: id,
            targetID: targetID,
            opener: openerTab,
            lastKnownURL: url.isEmpty ? "" : url,
            lastKnownTitle: title,
            page: page
        )
        tabByTargetID[targetID] = id
        if activeTabID == nil {
            setActive(id)
        }
        return id
    }

    private func removeTarget(_ targetID: String) async {
        guard let tabID = tabByTargetID.removeValue(forKey: targetID),
            let removed = entries.removeValue(forKey: tabID)
        else { return }
        purgeFromHistory(tabID)
        await removed.page.stopListening()
        if activeTabID == tabID {
            if let fallback = fallbackActiveTab(forClosed: removed) {
                setActive(fallback)
            } else {
                activeTabID = nil
            }
        }
    }

    private func fallbackActiveTab(forClosed entry: Entry) -> TabID? {
        if let opener = entry.opener, entries[opener] != nil {
            return opener
        }
        if let mru = activationHistory.last(where: { entries[$0] != nil }) {
            return mru
        }
        return entries.keys.max()
    }

    private func handleRootEvent(_ event: CDPEvent) {
        guard event.sessionId == nil else { return }
        switch event.method {
        case "Target.targetCreated":
            guard let info = event.params["targetInfo"],
                info["type"]?.stringValue == "page",
                let targetID = info["targetId"]?.stringValue,
                !closingTargetIDs.contains(targetID)
            else { return }
            let url = info["url"]?.stringValue ?? ""
            let title = info["title"]?.stringValue ?? ""
            let openerTargetID = info["openerId"]?.stringValue
            _ = registerPageTarget(targetID: targetID, url: url, title: title, openerTargetID: openerTargetID)

        case "Target.targetInfoChanged":
            guard let info = event.params["targetInfo"],
                info["type"]?.stringValue == "page",
                let targetID = info["targetId"]?.stringValue,
                !closingTargetIDs.contains(targetID),
                tabByTargetID[targetID] != nil
            else { return }
            let url = info["url"]?.stringValue ?? ""
            let title = info["title"]?.stringValue ?? ""
            let openerTargetID = info["openerId"]?.stringValue
            _ = registerPageTarget(targetID: targetID, url: url, title: title, openerTargetID: openerTargetID)

        case "Target.targetDestroyed":
            guard let targetID = event.params["targetId"]?.stringValue else { return }
            closingTargetIDs.remove(targetID)
            guard let tabID = tabByTargetID.removeValue(forKey: targetID),
                let removed = entries.removeValue(forKey: tabID)
            else { return }
            purgeFromHistory(tabID)
            if activeTabID == tabID {
                if let fallback = fallbackActiveTab(forClosed: removed) {
                    setActive(fallback)
                } else {
                    activeTabID = nil
                }
            }
            Task<Void, Never> {
                await removed.page.stopListening()
            }

        default:
            break
        }
    }

    private func send(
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
                    hint: "run `agent-browser session open` to start a new browser"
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

    private static func notFoundError(_ tab: TabID) -> ABError {
        ABError(
            .targetNotFound,
            "no tab \(tab) in this session",
            hint: "run `agent-browser tab list`",
            details: ["tab": .string(tab.rawValue)]
        )
    }
}
