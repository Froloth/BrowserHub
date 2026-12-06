public import ABCDP
public import ABCore
public import ABSystem
internal import Foundation

public struct NavigationOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var title: String
    public var generation: Int
    public var navigated: Bool
}

public struct ActionOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var navigated: Bool
    public var domChanged: Bool
    public var snapshot: Snapshot?
}

public struct WaitOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var matched: Bool
}

public struct EvalOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var value: JSONValue
}

public struct ScreenshotOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var path: String?
    public var bytes: Int
    public var base64: String?
}

public struct PropertyOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var property: PageProperty
    public var value: JSONValue
}

/// Owns the CDP page session, target/frame registry, and element ref table for one browser.
public actor BrowserPage {
    static let tabID = "t1"

    struct OOPIFInfo {
        var parentSessionID: String
        var parentFrameID: String
        var rootFrameID: String?
    }

    struct ResolvedElement {
        var backendNodeID: Int
        var objectID: String
        var sessionID: String
        var frameID: String
    }

    struct PendingOOPIF {
        var id: Int
        var task: Task<Void, Never>
    }

    enum PasswordElementState: Sendable {
        case password
        case notPassword
        case unknown
    }

    let connection: CDPConnection
    let process: ChildProcess
    let clock = ContinuousClock()

    var refs = RefTable()
    var attached = false
    var mainSessionID = ""
    var mainFrameID = ""
    var mainLoaderID = ""
    var currentURL = "about:blank"

    var frameDocuments: [String: FrameDocument] = [:]
    var frameSessions: [String: String] = [:]
    var oopifTargets: [String: OOPIFInfo] = [:]
    var pendingOOPIFs: [String: PendingOOPIF] = [:]
    private var nextOOPIFTaskID = 0
    var isolatedWorlds: [String: Int] = [:]

    var loadCounter = 0
    var withinDocumentCounter = 0
    var frameLoading: Set<String> = []
    private var eventTask: Task<Void, Never>?
    private var nextWaiterID = 0
    private var eventWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextScreenshotIndex = 0

    public init(connection: CDPConnection, process: ChildProcess) {
        self.connection = connection
        self.process = process
    }

    public func stopListening() {
        eventTask?.cancel()
        eventTask = nil
        for (_, entry) in pendingOOPIFs {
            entry.task.cancel()
        }
        pendingOOPIFs.removeAll()
        wakeEventWaiters()
    }

    public func collectRawSnapshot() async throws(ABError) -> (raw: RawSnapshot, url: String, title: String) {
        try await ensureAttached()
        return try await SnapshotCollector.collect(on: self)
    }

    public func snapshot(mode: SnapshotMode = .interactive) async throws(ABError) -> Snapshot {
        try await ensureAttached()
        let collected = try await SnapshotCollector.collect(on: self)
        var nodes = SnapshotNormalizer.normalize(collected.raw, options: SnapshotOptions(mode: mode))
        refs.assign(to: &nodes)
        return Snapshot(tab: Self.tabID, url: collected.url, title: collected.title, generation: refs.generation, nodes: nodes)
    }

    public func open(_ url: PageURL, timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await ensureAttached()
        let deadline = clock.now + timeout
        let preLoad = loadCounter
        let preWithin = withinDocumentCounter
        let preURL = currentURL

        let result = try await sendWithDeadline(deadline, what: "page open") { [self] in
            try await self.send("Page.navigate", params: ["url": .string(url.rawValue)], sessionID: self.mainSessionID)
        }
        if let errorText = result["errorText"]?.stringValue, !errorText.isEmpty {
            throw ABError(
                .navigationFailed,
                errorText,
                details: ["url": .string(url.rawValue)]
            )
        }
        let navigated = result["loaderId"] != nil
        if navigated {
            try await waitUntil(deadline: deadline, what: "page load") {
                loadCounter > preLoad && !frameLoading.contains(mainFrameID)
            }
        } else if currentURL != url.rawValue && withinDocumentCounter == preWithin && preURL != url.rawValue {
            // Same-document or about:blank transition completes synchronously or via navigatedWithinDocument.
            await waitNextEvent(until: min(deadline, clock.now + .milliseconds(100)))
        }
        await waitForPendingOOPIFs(until: deadline)
        let summary = try await readPageSummary()
        return NavigationOutcome(
            tab: Self.tabID,
            url: summary.url,
            title: summary.title,
            generation: refs.generation,
            navigated: navigated || summary.url != preURL
        )
    }

    public func back(timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await navigateHistory(delta: -1, timeout: timeout)
    }

    public func forward(timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await navigateHistory(delta: 1, timeout: timeout)
    }

    public func reload(timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await ensureAttached()
        let deadline = clock.now + timeout
        let preLoad = loadCounter
        _ = try await sendWithDeadline(deadline, what: "reload") { [self] in
            try await self.send("Page.reload", sessionID: self.mainSessionID)
        }
        try await waitUntil(deadline: deadline, what: "page reload") {
            loadCounter > preLoad && !frameLoading.contains(mainFrameID)
        }
        await waitForPendingOOPIFs(until: deadline)
        let summary = try await readPageSummary()
        return NavigationOutcome(
            tab: Self.tabID, url: summary.url, title: summary.title, generation: refs.generation, navigated: true)
    }

    public func click(
        target: ActionTarget,
        button: MouseButton = .left,
        doubleClick: Bool = false,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .click(target: target, button: button, doubleClick: doubleClick, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    public func fill(
        target: ActionTarget,
        value: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .fill(target: target, value: value, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    public func type(
        target: ActionTarget,
        text: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .type(target: target, text: text, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    public func press(
        key: KeyPress,
        target: ActionTarget? = nil,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .press(key: key, target: target, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    public func wait(spec: WaitSpec, timeout: Duration = .seconds(10)) async throws(ABError) -> WaitOutcome {
        try spec.validated()
        try await ensureAttached()
        return try await ActionExecutor.wait(spec, timeout: timeout, on: self)
    }

    public func eval(expression: String, timeout: Duration = .seconds(10)) async throws(ABError) -> EvalOutcome {
        try await ensureAttached()
        let deadline = clock.now + timeout
        let response = try await sendWithDeadline(deadline, what: "eval") { [self] in
            try await self.send(
                "Runtime.evaluate",
                params: [
                    "expression": .string(expression),
                    "returnByValue": true,
                    "awaitPromise": true,
                ],
                sessionID: self.mainSessionID
            )
        }
        if let exception = response["exceptionDetails"] {
            let message =
                exception["exception"]?["description"]?.stringValue
                ?? exception["text"]?.stringValue
                ?? "JavaScript evaluation threw an exception"
            throw ABError(.actionFailed, message)
        }
        let value = Self.extractEvalValue(from: response["result"])
        let summary = try await readPageSummary()
        return EvalOutcome(tab: Self.tabID, url: summary.url, generation: refs.generation, value: value)
    }

    public func screenshot(
        outputPath: String?,
        fullPage: Bool = false,
        inline: Bool = false,
        defaultDirectory: String,
        timeout: Duration = .seconds(15)
    ) async throws(ABError) -> ScreenshotOutcome {
        try await ensureAttached()
        let deadline = clock.now + timeout
        let result = try await sendWithDeadline(deadline, what: "screenshot") { [self] in
            try await self.send(
                "Page.captureScreenshot",
                params: [
                    "format": "png",
                    "captureBeyondViewport": .bool(fullPage),
                ],
                sessionID: self.mainSessionID
            )
        }
        guard let encoded = result["data"]?.stringValue, let data = Data(base64Encoded: encoded) else {
            throw ABError(.engineError, "Page.captureScreenshot did not return image data")
        }
        let summary = try await readPageSummary()

        var resolvedPath: String?
        if !inline || outputPath != nil {
            let destination: String
            if let outputPath {
                destination = outputPath
            } else {
                nextScreenshotIndex += 1
                try? FileManager.default.createDirectory(
                    atPath: defaultDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                destination = defaultDirectory + "/screenshot-\(nextScreenshotIndex).png"
            }
            let parent = URL(fileURLWithPath: destination).deletingLastPathComponent().path
            do {
                try FileManager.default.createDirectory(
                    atPath: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
            } catch {
                throw ABError(.actionFailed, "cannot write screenshot to \(destination): \(error.localizedDescription)")
            }
            resolvedPath = destination
        }

        return ScreenshotOutcome(
            tab: Self.tabID,
            url: summary.url,
            generation: refs.generation,
            path: resolvedPath,
            bytes: data.count,
            base64: inline ? encoded : nil
        )
    }

    public func get(
        property: PageProperty,
        target: ActionTarget? = nil,
        attribute: String? = nil,
        expectedGeneration: Int? = nil
    ) async throws(ABError) -> PropertyOutcome {
        try property.validate(target: target, attribute: attribute)
        try await ensureAttached()
        return try await ActionExecutor.getProperty(
            property, target: target, attribute: attribute, expectedGeneration: expectedGeneration, on: self)
    }

    // MARK: - Internal helpers shared with SnapshotCollector & ActionExecutor

    func ensureAttached() async throws(ABError) {
        if attached {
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
        let listener = Task { [weak self] in
            for await event in stream {
                await self?.handleEvent(event)
            }
            await self?.wakeEventWaiters()
        }
        eventTask = listener

        do throws(ABError) {
            let targetsResult = try await send("Target.getTargets")
            let targetInfos = targetsResult["targetInfos"]?.arrayValue ?? []
            let targetID: String
            if let existing = targetInfos.first(where: { $0["type"]?.stringValue == "page" })?["targetId"]?.stringValue {
                targetID = existing
            } else {
                let created = try await send("Target.createTarget", params: ["url": "about:blank"])
                guard let id = created["targetId"]?.stringValue else {
                    throw ABError(.engineError, "Target.createTarget did not return targetId")
                }
                targetID = id
            }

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
            attached = true
        } catch {
            listener.cancel()
            if eventTask != nil {
                eventTask = nil
            }
            throw error
        }
    }

    func send(_ method: String, params: JSONValue? = nil, sessionID: String? = nil) async throws(ABError) -> JSONValue {
        do {
            return try await connection.send(method, params: params, sessionID: sessionID)
        } catch let error as CDPError {
            throw Self.mapCDPError(error, method: method)
        } catch {
            throw ABError(.engineError, "\(method) failed: \(error)")
        }
    }

    /// Returns `nil` when the browser reports a remote CDP error (for example a stale node or missing frame),
    /// while still throwing `.browserCrashed` if the connection itself died.
    func sendAllowingRemoteFailure(
        _ method: String, params: JSONValue? = nil, sessionID: String? = nil
    ) async throws(ABError) -> JSONValue? {
        do {
            return try await connection.send(method, params: params, sessionID: sessionID)
        } catch let error as CDPError {
            switch error {
            case .remote:
                return nil
            case .connectionClosed, .malformedMessage:
                throw Self.mapCDPError(error, method: method)
            }
        } catch {
            throw ABError(.engineError, "\(method) failed: \(error)")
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

    func readPageSummary() async throws(ABError) -> (url: String, title: String) {
        let url = (try? await evalIsolatedOrMainString("location.href", sessionID: mainSessionID)) ?? currentURL
        currentURL = url
        let title = (try? await evalIsolatedOrMainString("document.title", sessionID: mainSessionID)) ?? ""
        return (url, title)
    }

    func isolatedContextID(frameID: String, sessionID: String) async throws(ABError) -> Int {
        if let existing = isolatedWorlds[frameID] {
            return existing
        }
        let result = try await send(
            "Page.createIsolatedWorld",
            params: [
                "frameId": .string(frameID),
                "worldName": "agent-browser",
                "grantUniveralAccess": true,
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
            if let status = process.exitStatus {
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
        preLoadCount: Int,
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

    func isMainFrameLoading() -> Bool {
        frameLoading.contains(mainFrameID)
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

    // MARK: - Private helpers

    private func runAction(
        _ command: ActionCommand,
        includeSnapshot: Bool,
        timeout: Duration
    ) async throws(ABError) -> ActionOutcome {
        try await ensureAttached()
        let steps = ActionPlanner.plan(command)
        return try await ActionExecutor.execute(
            steps, includeSnapshot: includeSnapshot, timeout: timeout, on: self)
    }

    private func navigateHistory(delta: Int, timeout: Duration) async throws(ABError) -> NavigationOutcome {
        try await ensureAttached()
        let deadline = clock.now + timeout
        let history = try await send("Page.getNavigationHistory", sessionID: mainSessionID)
        guard let currentIndex = history["currentIndex"]?.intValue,
            let entries = history["entries"]?.arrayValue
        else {
            throw ABError(.engineError, "Page.getNavigationHistory returned an unexpected shape")
        }
        let targetIndex = currentIndex + delta
        guard entries.indices.contains(targetIndex), let entryID = entries[targetIndex]["id"]?.intValue else {
            let summary = try await readPageSummary()
            return NavigationOutcome(
                tab: Self.tabID, url: summary.url, title: summary.title, generation: refs.generation, navigated: false)
        }

        let preLoad = loadCounter
        let preWithin = withinDocumentCounter
        let preURL = currentURL
        _ = try await sendWithDeadline(deadline, what: "history navigation") { [self] in
            try await self.send(
                "Page.navigateToHistoryEntry",
                params: ["entryId": .number(Double(entryID))],
                sessionID: self.mainSessionID
            )
        }
        try await waitUntil(deadline: deadline, what: "history navigation") {
            !frameLoading.contains(mainFrameID)
                && (loadCounter > preLoad || withinDocumentCounter > preWithin || currentURL != preURL)
        }
        await waitForPendingOOPIFs(until: deadline)
        let summary = try await readPageSummary()
        return NavigationOutcome(
            tab: Self.tabID, url: summary.url, title: summary.title, generation: refs.generation, navigated: true)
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

    private func waitNextEvent(until deadline: ContinuousClock.Instant) async {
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

    private func wakeEventWaiters() {
        let waiters = eventWaiters
        eventWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume()
        }
    }

    private func handleEvent(_ event: CDPEvent) {
        switch event.method {
        case "Page.frameStartedLoading":
            if let fid = event.params["frameId"]?.stringValue {
                frameLoading.insert(fid)
            }
        case "Page.frameStoppedLoading":
            if let fid = event.params["frameId"]?.stringValue {
                frameLoading.remove(fid)
            }
        case "Page.loadEventFired":
            if event.sessionId == mainSessionID {
                loadCounter += 1
            }
        case "Page.frameNavigated":
            guard let frame = event.params["frame"],
                let fid = frame["id"]?.stringValue,
                let loaderID = frame["loaderId"]?.stringValue
            else { break }
            isolatedWorlds[fid] = nil
            if fid == mainFrameID {
                if let url = frame["url"]?.stringValue {
                    currentURL = url
                }
                if loaderID != mainLoaderID {
                    mainLoaderID = loaderID
                    refs.mainFrameNavigated()
                    frameDocuments = [mainFrameID: FrameDocument(frameID: mainFrameID, loaderID: mainLoaderID)]
                    frameSessions = [mainFrameID: mainSessionID]
                } else {
                    frameDocuments[mainFrameID] = FrameDocument(frameID: mainFrameID, loaderID: loaderID)
                }
            } else {
                if frameDocuments[fid]?.loaderID != loaderID {
                    refs.frameInvalidated(frameID: fid)
                }
                frameDocuments[fid] = FrameDocument(frameID: fid, loaderID: loaderID)
                if let sid = event.sessionId {
                    frameSessions[fid] = sid
                }
            }
        case "Page.navigatedWithinDocument":
            if event.params["frameId"]?.stringValue == mainFrameID {
                if let url = event.params["url"]?.stringValue {
                    currentURL = url
                }
                withinDocumentCounter += 1
            }
        case "Page.frameDetached":
            if let fid = event.params["frameId"]?.stringValue {
                isolatedWorlds[fid] = nil
                refs.frameInvalidated(frameID: fid)
                frameDocuments[fid] = nil
                frameSessions[fid] = nil
            }
        case "Target.attachedToTarget":
            guard let info = event.params["targetInfo"],
                info["type"]?.stringValue == "iframe",
                let childSID = event.params["sessionId"]?.stringValue
            else { break }
            let parentSID = event.sessionId ?? mainSessionID
            let parentFID = info["parentFrameId"]?.stringValue ?? mainFrameID
            oopifTargets[childSID] = OOPIFInfo(parentSessionID: parentSID, parentFrameID: parentFID, rootFrameID: nil)
            pendingOOPIFs[childSID]?.task.cancel()
            nextOOPIFTaskID += 1
            let taskID = nextOOPIFTaskID
            let task = Task<Void, Never> { [weak self] in
                await self?.initializeOOPIFSession(childSID, taskID: taskID)
            }
            pendingOOPIFs[childSID] = PendingOOPIF(id: taskID, task: task)
        case "Target.detachedFromTarget":
            if let childSID = event.params["sessionId"]?.stringValue {
                pendingOOPIFs.removeValue(forKey: childSID)?.task.cancel()
                if let info = oopifTargets.removeValue(forKey: childSID), let rootFID = info.rootFrameID {
                    isolatedWorlds[rootFID] = nil
                    refs.frameInvalidated(frameID: rootFID)
                    frameDocuments[rootFID] = nil
                }
                frameSessions = frameSessions.filter { $0.value != childSID }
            }
        default:
            break
        }
        wakeEventWaiters()
    }

    private func initializeOOPIFSession(_ sessionID: String, taskID: Int) async {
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

    private static func mapCDPError(_ error: CDPError, method: String) -> ABError {
        switch error {
        case .connectionClosed:
            ABError(
                .browserCrashed,
                "the browser closed the debugging connection",
                hint: "run `agent-browser session open` to start a new browser"
            )
        case .remote(_, let message):
            ABError(.engineError, "\(method) failed: \(message)")
        case .malformedMessage(let reason):
            ABError(.engineError, "malformed CDP message for \(method): \(reason)")
        }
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
}
