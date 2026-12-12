internal import ABCDP
internal import ABCore
internal import ABSystem

/// CDP event bookkeeping and the event-driven waits built on it.
extension BrowserPage {
    public func stopListening() {
        eventTask?.cancel()
        eventTask = nil
        for (_, entry) in pendingOOPIFs {
            entry.task.cancel()
        }
        pendingOOPIFs.removeAll()
        resetScreencast()
        wakeEventWaiters()
    }

    // MARK: - Waiting

    func waitForPendingOOPIFs(until deadline: ContinuousClock.Instant) async {
        while !pendingOOPIFs.isEmpty {
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero else { return }
            let entries = Array(pendingOOPIFs.values)
            _ = try? await withDeadline(remaining, clock: clock, what: "OOPIF attach") {
                for entry in entries {
                    await entry.task.value
                }
            }
        }
    }

    func waitUntil(
        deadline: ContinuousClock.Instant,
        what: String,
        condition: () -> Bool
    ) async throws(ABError) {
        while !condition() {
            if let interruption = dialogInterruption() {
                throw interruption
            }
            if let status = process?.exitStatus {
                throw ABError(.browserCrashed, "the browser exited (\(status)) during \(what)")
            }
            guard clock.now < deadline else {
                throw ABError(.timeout, "\(what) timed out", retryable: true)
            }
            await waitNextEvent(until: deadline)
        }
    }

    func waitForActionSettle(
        preMainLoaderID: String,
        deadline: ContinuousClock.Instant
    ) async throws(ABError) {
        let probeDeadline = min(deadline, clock.now + .milliseconds(60))
        while clock.now < probeDeadline {
            if mainLoaderID != preMainLoaderID || frameLoading.contains(mainFrameID) {
                break
            }
            await waitNextEvent(until: probeDeadline)
        }
        if mainLoaderID != preMainLoaderID || frameLoading.contains(mainFrameID) {
            try await waitUntil(deadline: deadline, what: "navigation after action") {
                !frameLoading.contains(mainFrameID)
            }
        }
        try? await clock.sleep(for: .milliseconds(20))
    }

    func isMainFrameLoading() -> Bool {
        frameLoading.contains(mainFrameID)
    }

    func waitNextEvent(until deadline: ContinuousClock.Instant) async {
        let remaining = clock.now.duration(to: deadline)
        guard remaining > .zero else { return }
        nextWaiterID += 1
        let id = nextWaiterID
        let timeoutTask = Task { [weak self, clock] in
            do {
                try await clock.sleep(for: remaining)
                await self?.cancelEventWaiter(id)
            } catch {}
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    eventWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelEventWaiter(id) }
        }
        timeoutTask.cancel()
    }

    private func cancelEventWaiter(_ id: Int) {
        eventWaiters.removeValue(forKey: id)?.resume()
    }

    func wakeEventWaiters() {
        let waiters = eventWaiters
        eventWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume()
        }
    }

    // MARK: - Event handling

    func handleEvent(_ event: CDPEvent) {
        guard let eventSID = event.sessionId,
            eventSID == mainSessionID || oopifTargets[eventSID] != nil
        else {
            return
        }
        switch event.method {
        case "Page.frameStartedLoading", "Page.frameStoppedLoading", "Page.loadEventFired":
            handleLoadingEvent(event)
        case "Page.frameNavigated":
            handleFrameNavigated(event)
        case "Page.navigatedWithinDocument":
            handleNavigatedWithinDocument(event)
        case "Page.frameDetached":
            handleFrameDetached(event)
        case "Target.attachedToTarget":
            handleTargetAttached(event, parentSessionID: eventSID)
        case "Target.detachedFromTarget":
            handleTargetDetached(event)
        case "Page.javascriptDialogOpening", "Page.javascriptDialogClosed":
            handleDialogEvent(event)
            emitDialogSignal(event)
        case "Page.screencastFrame", "Input.dragIntercepted":
            handleInputEvent(event)
        default:
            handleTelemetryEvent(event)
        }
        wakeEventWaiters()
    }

    /// A pixel frame of the screencast, or the data of a drag the browser handed over instead of starting.
    private func handleInputEvent(_ event: CDPEvent) {
        if event.method == "Input.dragIntercepted" {
            interceptedDrag = event.params["data"]
        } else {
            handleScreencastFrame(event)
        }
    }

    private func handleLoadingEvent(_ event: CDPEvent) {
        let fid = event.params["frameId"]?.stringValue
        switch event.method {
        case "Page.frameStartedLoading":
            if let fid {
                frameLoading.insert(fid)
            }
        case "Page.frameStoppedLoading":
            if let fid {
                frameLoading.remove(fid)
            }
        case "Page.loadEventFired":
            if event.sessionId == mainSessionID {
                loadCounter += 1
            }
        default:
            break
        }
    }

    private func handleFrameNavigated(_ event: CDPEvent) {
        guard let frame = event.params["frame"],
            let fid = frame["id"]?.stringValue,
            let loaderID = frame["loaderId"]?.stringValue
        else { return }
        isolatedWorlds[fid] = nil
        guard fid == mainFrameID else {
            if frameDocuments[fid]?.loaderID != loaderID {
                refs.frameInvalidated(frameID: fid)
            }
            frameDocuments[fid] = FrameDocument(frameID: fid, loaderID: loaderID)
            if let sid = event.sessionId {
                frameSessions[fid] = sid
            }
            return
        }
        if let url = frame["url"]?.stringValue {
            currentURL = url
        }
        if loaderID != mainLoaderID {
            mainLoaderID = loaderID
            refs.mainFrameNavigated()
            diffBaselines.removeAll()
            frameDocuments = [mainFrameID: FrameDocument(frameID: mainFrameID, loaderID: mainLoaderID)]
            frameSessions = [mainFrameID: mainSessionID]
        } else {
            frameDocuments[mainFrameID] = FrameDocument(frameID: mainFrameID, loaderID: loaderID)
        }
    }

    private func handleNavigatedWithinDocument(_ event: CDPEvent) {
        guard event.params["frameId"]?.stringValue == mainFrameID else { return }
        if let url = event.params["url"]?.stringValue {
            currentURL = url
        }
        withinDocumentCounter += 1
    }

    private func handleFrameDetached(_ event: CDPEvent) {
        guard let fid = event.params["frameId"]?.stringValue else { return }
        isolatedWorlds[fid] = nil
        refs.frameInvalidated(frameID: fid)
        frameDocuments[fid] = nil
        frameSessions[fid] = nil
    }

    private func handleTargetAttached(_ event: CDPEvent, parentSessionID: String) {
        guard let info = event.params["targetInfo"],
            info["type"]?.stringValue == "iframe",
            let childSID = event.params["sessionId"]?.stringValue
        else { return }
        let parentFID = info["parentFrameId"]?.stringValue ?? mainFrameID
        oopifTargets[childSID] = OOPIFInfo(
            parentSessionID: parentSessionID, parentFrameID: parentFID, rootFrameID: nil)
        pendingOOPIFs[childSID]?.task.cancel()
        nextOOPIFTaskID += 1
        let taskID = nextOOPIFTaskID
        let task = Task<Void, Never> { [weak self] in
            await self?.initializeOOPIFSession(childSID, taskID: taskID)
        }
        pendingOOPIFs[childSID] = PendingOOPIF(id: taskID, task: task)
    }

    private func handleTargetDetached(_ event: CDPEvent) {
        guard let childSID = event.params["sessionId"]?.stringValue else { return }
        dropDialog(ofSession: childSID)
        pendingOOPIFs.removeValue(forKey: childSID)?.task.cancel()
        if let info = oopifTargets.removeValue(forKey: childSID), let rootFID = info.rootFrameID {
            isolatedWorlds[rootFID] = nil
            refs.frameInvalidated(frameID: rootFID)
            frameDocuments[rootFID] = nil
        }
        frameSessions = frameSessions.filter { $0.value != childSID }
    }
}
