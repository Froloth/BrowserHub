internal import ABCDP
internal import ABCore
internal import ABSystem

/// Page-target discovery: initial target sync, root `Target.*` events, and tab registration.
extension BrowserTabs {
    func ensureInitialized() async throws(ABError) {
        if initialized {
            if let status = process?.exitStatus {
                throw ABError(
                    .browserCrashed,
                    "the browser exited (\(status))",
                    hint: "run `froloth-browser session open` to start a new browser"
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
            if activeTabID == nil, let firstID = entries.keys.min() {
                setActive(firstID)
            }
            initialized = true
        } catch {
            listener.cancel()
            eventTask = nil
            throw error
        }
    }

    func syncTargets(deadline: ContinuousClock.Instant? = nil) async throws(ABError) {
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
        let activeTabIsOpen = activeTabID.map { entries[$0] != nil } ?? false
        if !activeTabIsOpen, let fallback = entries.keys.min() {
            setActive(fallback)
        }
    }

    func createAndRegisterBlankTab(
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
        let page = BrowserPage(
            tabID: id, targetID: targetID, connection: connection, process: process, signals: signals)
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

    func removeTarget(_ targetID: String) async {
        guard let tabID = tabByTargetID.removeValue(forKey: targetID),
            let removed = entries.removeValue(forKey: tabID)
        else { return }
        purgeFromHistory(tabID)
        await removed.page.stopListening()
        reassignActiveTab(afterRemoving: tabID, entry: removed)
    }

    func fallbackActiveTab(forClosed entry: Entry) -> TabID? {
        if let opener = entry.opener, entries[opener] != nil {
            return opener
        }
        if let mru = activationHistory.last(where: { entries[$0] != nil }) {
            return mru
        }
        return entries.keys.max()
    }

    private func reassignActiveTab(afterRemoving tabID: TabID, entry: Entry) {
        guard activeTabID == tabID else { return }
        if let fallback = fallbackActiveTab(forClosed: entry) {
            setActive(fallback)
        } else {
            activeTabID = nil
        }
    }

    // MARK: - Root target events

    private func handleRootEvent(_ event: CDPEvent) {
        guard event.sessionId == nil else { return }
        switch event.method {
        case "Target.targetCreated":
            registerTargetInfo(from: event, requireKnownTarget: false)
        case "Target.targetInfoChanged":
            registerTargetInfo(from: event, requireKnownTarget: true)
        case "Target.targetDestroyed":
            handleTargetDestroyed(event)
        default:
            break
        }
    }

    private func registerTargetInfo(from event: CDPEvent, requireKnownTarget: Bool) {
        guard let info = event.params["targetInfo"],
            info["type"]?.stringValue == "page",
            let targetID = info["targetId"]?.stringValue,
            !closingTargetIDs.contains(targetID),
            !requireKnownTarget || tabByTargetID[targetID] != nil
        else { return }
        let url = info["url"]?.stringValue ?? ""
        let title = info["title"]?.stringValue ?? ""
        let openerTargetID = info["openerId"]?.stringValue
        _ = registerPageTarget(targetID: targetID, url: url, title: title, openerTargetID: openerTargetID)
    }

    private func handleTargetDestroyed(_ event: CDPEvent) {
        guard let targetID = event.params["targetId"]?.stringValue else { return }
        closingTargetIDs.remove(targetID)
        guard let tabID = tabByTargetID.removeValue(forKey: targetID),
            let removed = entries.removeValue(forKey: tabID)
        else { return }
        purgeFromHistory(tabID)
        reassignActiveTab(afterRemoving: tabID, entry: removed)
        Task<Void, Never> {
            await removed.page.stopListening()
        }
    }
}
