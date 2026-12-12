internal import ABCDP
internal import ABCore
internal import ABSystem

/// Session attachment, CDP request plumbing, and frame/world registry helpers shared with
/// `SnapshotCollector` and `ActionExecutor`.
extension BrowserPage {
    // MARK: - Attachment

    func ensureAttached() async throws(ABError) {
        if attached {
            if let status = process?.exitStatus {
                throw ABError(
                    .browserCrashed,
                    "the browser exited (\(status))",
                    hint: "run `froloth-browser session open` to start a new browser"
                )
            }
            return
        }

        let listener = await startEventListener()
        do throws(ABError) {
            try await attachMainSession()
            if frameLoading.contains(mainFrameID) || currentURL.isEmpty || isWaitingForHintedURL {
                await waitForInitialDocument()
            }
            attached = true
        } catch {
            listener.cancel()
            if eventTask != nil {
                eventTask = nil
            }
            throw error
        }
    }

    private var isWaitingForHintedURL: Bool {
        currentURL == "about:blank" && !hintedURL.isEmpty && hintedURL != "about:blank"
    }

    private func startEventListener() async -> Task<Void, Never> {
        eventTask?.cancel()
        eventTask = nil
        let stream = await connection.events()
        let listener = Task { [weak self] in
            for await event in stream {
                await self?.handleEvent(event)
            }
            await self?.wakeEventWaiters()
        }
        eventTask = listener
        return listener
    }

    private func attachMainSession() async throws(ABError) {
        let attachedResult = try await send(
            "Target.attachToTarget",
            params: ["targetId": .string(targetID), "flatten": true]
        )
        guard let sessionID = attachedResult["sessionId"]?.stringValue else {
            throw ABError(.engineError, "Target.attachToTarget did not return sessionId")
        }
        mainSessionID = sessionID

        _ = try await send("Page.enable", sessionID: mainSessionID)
        _ = try await send("DOM.enable", sessionID: mainSessionID)
        _ = try await send("Runtime.enable", sessionID: mainSessionID)
        try await enableTelemetryDomains()
        _ = try await send(
            "Target.setAutoAttach",
            params: ["autoAttach": true, "waitForDebuggerOnStart": false, "flatten": true],
            sessionID: mainSessionID
        )

        let frameTree = try await send("Page.getFrameTree", sessionID: mainSessionID)
        guard let frame = frameTree["frameTree"]?["frame"],
            let fid = frame["id"]?.stringValue,
            let loaderID = frame["loaderId"]?.stringValue
        else {
            throw ABError(.engineError, "Page.getFrameTree returned an unexpected shape")
        }
        mainFrameID = fid
        mainLoaderID = loaderID
        currentURL = frame["url"]?.stringValue ?? "about:blank"
        frameDocuments[fid] = FrameDocument(frameID: fid, loaderID: loaderID)
        frameSessions[fid] = mainSessionID
    }

    /// Polls for up to three seconds until the first document of a freshly attached tab finishes loading.
    private func waitForInitialDocument() async {
        let attachDeadline = clock.now + .seconds(3)
        while clock.now < attachDeadline {
            await refreshInitialFrame(deadline: attachDeadline)
            if await isInitialDocumentReady(deadline: attachDeadline) {
                break
            }
            await waitNextEvent(until: min(clock.now + .milliseconds(50), attachDeadline))
        }
    }

    private func refreshInitialFrame(deadline: ContinuousClock.Instant) async {
        let refreshedTree = try? await sendWithDeadline(deadline, what: "initial frame tree") { [self] in
            try await self.send("Page.getFrameTree", sessionID: self.mainSessionID)
        }
        guard let refreshedTree,
            let refreshedFrame = refreshedTree["frameTree"]?["frame"],
            let refreshedFID = refreshedFrame["id"]?.stringValue,
            let refreshedLoader = refreshedFrame["loaderId"]?.stringValue,
            refreshedFID == mainFrameID
        else { return }
        let refreshedURL = refreshedFrame["url"]?.stringValue ?? currentURL
        guard refreshedLoader != mainLoaderID || (!refreshedURL.isEmpty && currentURL.isEmpty)
            || currentURL == "about:blank"
        else { return }
        mainLoaderID = refreshedLoader
        currentURL = refreshedURL
        frameDocuments[refreshedFID] = FrameDocument(frameID: refreshedFID, loaderID: refreshedLoader)
        frameSessions[refreshedFID] = mainSessionID
    }

    private func isInitialDocumentReady(deadline: ContinuousClock.Instant) async -> Bool {
        guard !frameLoading.contains(mainFrameID), !currentURL.isEmpty, !isWaitingForHintedURL else {
            return false
        }
        let ready = try? await sendWithDeadline(deadline, what: "initial readyState") { [self] in
            try await self.send(
                "Runtime.evaluate",
                params: ["expression": "document.readyState", "returnByValue": true],
                sessionID: self.mainSessionID
            )
        }
        return ready?["result"]?["value"]?.stringValue == "complete"
    }

    func initializeOOPIFSession(_ sessionID: String, taskID: Int) async {
        defer {
            if pendingOOPIFs[sessionID]?.id == taskID {
                pendingOOPIFs[sessionID] = nil
            }
        }
        let initDeadline = clock.now + .seconds(5)
        _ = try? await sendWithDeadline(initDeadline, what: "OOPIF Page.enable") { [connection] in
            try await connection.send("Page.enable", sessionID: sessionID)
        }
        _ = try? await sendWithDeadline(initDeadline, what: "OOPIF DOM.enable") { [connection] in
            try await connection.send("DOM.enable", sessionID: sessionID)
        }
        _ = try? await sendWithDeadline(initDeadline, what: "OOPIF Runtime.enable") { [connection] in
            try await connection.send("Runtime.enable", sessionID: sessionID)
        }
        _ = try? await sendWithDeadline(initDeadline, what: "OOPIF Target.setAutoAttach") { [connection] in
            try await connection.send(
                "Target.setAutoAttach",
                params: ["autoAttach": true, "waitForDebuggerOnStart": false, "flatten": true],
                sessionID: sessionID
            )
        }
    }

    // MARK: - CDP requests

    /// Sends a command. While a JavaScript dialog blocks the page, renderer commands fail at once.
    func send(_ method: String, params: JSONValue? = nil, sessionID: String? = nil) async throws(ABError) -> JSONValue {
        try checkDialog(before: method)
        do {
            return try await interruptibleSend(method, params: params, sessionID: sessionID)
        } catch let error as CDPError {
            throw Self.mapCDPError(error, method: method)
        } catch {
            throw dialogInterruption() ?? ABError(.engineError, "\(method) failed: \(error)")
        }
    }

    /// Returns `nil` when the browser reports a remote CDP error (for example a stale node or missing frame),
    /// while still throwing `.browserCrashed` if the connection itself died.
    func sendAllowingRemoteFailure(
        _ method: String, params: JSONValue? = nil, sessionID: String? = nil
    ) async throws(ABError) -> JSONValue? {
        try checkDialog(before: method)
        do {
            return try await interruptibleSend(method, params: params, sessionID: sessionID)
        } catch let error as CDPError {
            switch error {
            case .remote:
                return nil
            case .connectionClosed, .malformedMessage:
                throw Self.mapCDPError(error, method: method)
            }
        } catch {
            throw dialogInterruption() ?? ABError(.engineError, "\(method) failed: \(error)")
        }
    }

    func sendWithDeadline(
        _ deadline: ContinuousClock.Instant,
        what: String,
        operation: @escaping @Sendable () async throws -> JSONValue
    ) async throws(ABError) -> JSONValue {
        let remaining = max(clock.now.duration(to: deadline), .milliseconds(1))
        do {
            return try await withDeadline(remaining, clock: clock, what: what, operation: operation)
        } catch let error as ABError {
            throw error
        } catch let error as CDPError {
            throw Self.mapCDPError(error, method: what)
        } catch {
            throw ABError(.engineError, "\(what) failed: \(error)")
        }
    }

    private static func mapCDPError(_ error: CDPError, method: String) -> ABError {
        switch error {
        case .connectionClosed:
            ABError(
                .browserCrashed,
                "the browser closed the debugging connection",
                hint: "run `froloth-browser session open` to start a new browser"
            )
        case .remote(_, let message):
            ABError(.engineError, "\(method) failed: \(message)")
        case .malformedMessage(let reason):
            ABError(.engineError, "malformed CDP message for \(method): \(reason)")
        }
    }

    // MARK: - Page summary

    func readPageSummary() async -> PageSummary {
        let url = (try? await evalIsolatedOrMainString("location.href", sessionID: mainSessionID)) ?? currentURL
        currentURL = url
        let title = (try? await evalIsolatedOrMainString("document.title", sessionID: mainSessionID)) ?? ""
        return PageSummary(url: url, title: title)
    }

    func liveSummaryIfAttached(timeout: Duration = .milliseconds(300)) async -> PageSummary? {
        guard attached else { return nil }
        let deadline = clock.now + timeout
        let response = try? await sendWithDeadline(deadline, what: "tab summary") { [self] in
            try await self.send(
                "Runtime.evaluate",
                params: ["expression": "({url: location.href, title: document.title})", "returnByValue": true],
                sessionID: self.mainSessionID
            )
        }
        guard let response, let dict = response["result"]?["value"] else { return nil }
        let url = dict["url"]?.stringValue ?? currentURL
        let title = dict["title"]?.stringValue ?? ""
        if !url.isEmpty {
            currentURL = url
        }
        return PageSummary(url: url, title: title)
    }

    private func evalIsolatedOrMainString(_ expression: String, sessionID: String) async throws(ABError) -> String? {
        let deadline = clock.now + .seconds(5)
        let response = try await sendWithDeadline(deadline, what: "page summary") { [self] in
            try await self.send(
                "Runtime.evaluate",
                params: ["expression": .string(expression), "returnByValue": true],
                sessionID: sessionID
            )
        }
        return response["result"]?["value"]?.stringValue
    }

    static func extractEvalValue(from object: JSONValue?) -> JSONValue {
        guard let object else { return .null }
        if object["type"]?.stringValue == "undefined" || object["subtype"]?.stringValue == "null" {
            return .null
        }
        if let value = object["value"] {
            return value
        }
        if let unserializable = object["unserializableValue"]?.stringValue {
            return .string(unserializable)
        }
        if let description = object["description"]?.stringValue {
            return .string(description)
        }
        return .null
    }

    // MARK: - Frame and world registry

    func isolatedContextID(frameID: String, sessionID: String) async throws(ABError) -> Int {
        if let existing = isolatedWorlds[frameID] {
            return existing
        }
        let result = try await send(
            "Page.createIsolatedWorld",
            params: [
                "frameId": .string(frameID),
                "worldName": "froloth-browser",
                "grantUniveralAccess": true
            ],
            sessionID: sessionID
        )
        guard let contextID = result["executionContextId"]?.intValue else {
            throw ABError(.engineError, "Page.createIsolatedWorld did not return executionContextId")
        }
        isolatedWorlds[frameID] = contextID
        return contextID
    }

    func resetIsolatedContext(frameID: String) {
        isolatedWorlds[frameID] = nil
    }

    func updateFrameRegistry(
        documents: [String: FrameDocument],
        sessions: [String: String],
        oopifRootFrames: [String: String]
    ) {
        for (fid, doc) in documents {
            frameDocuments[fid] = doc
        }
        for (fid, sid) in sessions {
            frameSessions[fid] = sid
        }
        for (sid, rootFID) in oopifRootFrames {
            oopifTargets[sid]?.rootFrameID = rootFID
        }
    }

    func passwordElementState(backendNodeID: Int, sessionID: String) async throws(ABError) -> PasswordElementState {
        guard let described = try await sendAllowingRemoteFailure(
            "DOM.describeNode",
            params: ["backendNodeId": .number(Double(backendNodeID))],
            sessionID: sessionID
        ),
            let node = described["node"],
            let nodeName = node["nodeName"]?.stringValue
        else { return .unknown }

        guard nodeName.uppercased() == "INPUT" else { return .notPassword }

        let attrs = (node["attributes"]?.arrayValue ?? []).map { $0.stringValue ?? "" }
        var index = 0
        while index + 1 < attrs.count {
            if attrs[index].lowercased() == "type", attrs[index + 1].lowercased() == "password" {
                return .password
            }
            index += 2
        }
        return .notPassword
    }
}
