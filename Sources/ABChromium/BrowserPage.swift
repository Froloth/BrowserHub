public import ABCDP
public import ABCore
public import ABSystem
internal import Foundation

/// Owns the CDP page session, target/frame registry, and element ref table for one tab.
public actor BrowserPage {
    nonisolated public let tabID: TabID
    nonisolated let targetID: String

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
    var hintedURL = ""

    var frameDocuments: [String: FrameDocument] = [:]
    var frameSessions: [String: String] = [:]
    var oopifTargets: [String: OOPIFInfo] = [:]
    var pendingOOPIFs: [String: PendingOOPIF] = [:]
    var nextOOPIFTaskID = 0
    var isolatedWorlds: [String: Int] = [:]

    var loadCounter = 0
    var withinDocumentCounter = 0
    var frameLoading: Set<String> = []
    var eventTask: Task<Void, Never>?
    var nextWaiterID = 0
    var eventWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    var nextScreenshotIndex = 0

    public init(tabID: TabID, targetID: String, connection: CDPConnection, process: ChildProcess) {
        self.tabID = tabID
        self.targetID = targetID
        self.connection = connection
        self.process = process
    }

    func noteTargetURL(_ url: String) {
        if !url.isEmpty {
            hintedURL = url
        }
    }

    func currentGeneration() -> Int {
        refs.generation
    }

    public func collectRawSnapshot() async throws(ABError) -> CollectedRawSnapshot {
        try await ensureAttached()
        return try await SnapshotCollector.collect(on: self)
    }

    public func snapshot(mode: SnapshotMode = .interactive) async throws(ABError) -> Snapshot {
        try await ensureAttached()
        let collected = try await SnapshotCollector.collect(on: self)
        var nodes = SnapshotNormalizer.normalize(collected.raw, options: SnapshotOptions(mode: mode))
        refs.assign(to: &nodes)
        return Snapshot(
            tab: tabID.rawValue,
            url: collected.url,
            title: collected.title,
            generation: refs.generation,
            nodes: nodes
        )
    }

}

// MARK: - Navigation

extension BrowserPage {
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
        let summary = await readPageSummary()
        return NavigationOutcome(
            tab: tabID.rawValue,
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
        return await navigationOutcome(navigated: true)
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
            return await navigationOutcome(navigated: false)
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
        return await navigationOutcome(navigated: true)
    }

    private func navigationOutcome(navigated: Bool) async -> NavigationOutcome {
        let summary = await readPageSummary()
        return NavigationOutcome(
            tab: tabID.rawValue,
            url: summary.url,
            title: summary.title,
            generation: refs.generation,
            navigated: navigated
        )
    }

}

// MARK: - Page queries

extension BrowserPage {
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
                    "awaitPromise": true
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
        let summary = await readPageSummary()
        return EvalOutcome(tab: tabID.rawValue, url: summary.url, generation: refs.generation, value: value)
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
                    "captureBeyondViewport": .bool(fullPage)
                ],
                sessionID: self.mainSessionID
            )
        }
        guard let encoded = result["data"]?.stringValue, let data = Data(base64Encoded: encoded) else {
            throw ABError(.engineError, "Page.captureScreenshot did not return image data")
        }
        let summary = await readPageSummary()

        var resolvedPath: String?
        if !inline || outputPath != nil {
            resolvedPath = try writeScreenshot(data, to: outputPath, defaultDirectory: defaultDirectory)
        }

        return ScreenshotOutcome(
            tab: tabID.rawValue,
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

    /// Writes PNG data to `outputPath`, or to a numbered file in `defaultDirectory`, and returns the path written.
    private func writeScreenshot(
        _ data: Data,
        to outputPath: String?,
        defaultDirectory: String
    ) throws(ABError) -> String {
        let destination: String
        if let outputPath {
            destination = outputPath
        } else {
            nextScreenshotIndex += 1
            try? FileManager.default.createDirectory(
                atPath: defaultDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            destination = defaultDirectory + "/screenshot-\(tabID.rawValue)-\(nextScreenshotIndex).png"
        }
        let parent = URL(fileURLWithPath: destination).deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(
                atPath: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
        } catch {
            throw ABError(.actionFailed, "cannot write screenshot to \(destination): \(error.localizedDescription)")
        }
        return destination
    }
}

// MARK: - Actions

extension BrowserPage {
    public func click(
        target: ActionTarget,
        button: MouseButton = .left,
        doubleClick: Bool = false,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .click(
                target: target,
                options: ClickOptions(button: button, doubleClick: doubleClick),
                expectedGeneration: expectedGeneration
            ),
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
}
