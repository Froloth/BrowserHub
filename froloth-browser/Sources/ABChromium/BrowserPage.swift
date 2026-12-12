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
    /// Nil when the browser was started elsewhere and attached through `ExternalBrowserAttacher`.
    let process: ChildProcess?
    /// Where console, network, and dialog signals of this tab go.
    let signals: PageSignalRelay
    let clock = ContinuousClock()

    var refs = RefTable()
    /// What `snapshot --diff` compares against, per mode and filter. Cleared when the main frame loads a new
    /// document.
    var diffBaselines: [DiffBaselineKey: Snapshot] = [:]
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
    /// Whether page console messages and exceptions are recorded. It needs `Runtime.enable`, which pages can
    /// detect, so it is off until `console capture on`.
    var captureConsole = false
    /// The drag data of the browser's last intercepted drag (`Input.dragIntercepted`), while a drag runs.
    var interceptedDrag: JSONValue?
    /// When the last `<select>` type-ahead of this tab ended.
    var lastTypeAhead: ContinuousClock.Instant?

    var loadCounter = 0
    var withinDocumentCounter = 0
    var frameLoading: Set<String> = []
    var eventTask: Task<Void, Never>?
    var nextWaiterID = 0
    var eventWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    var nextScreenshotIndex = 0
    var nextPDFIndex = 0

    /// The JavaScript dialog that blocks the page, and the CDP session that reported it.
    var openDialog: OpenDialog?
    /// Counts dialogs opened, so a command can tell whether one opened while it ran.
    var dialogSequence = 0
    var nextInFlightID = 0
    /// CDP commands waiting on the renderer; a dialog that opens cancels them.
    var inFlightSends: [Int: Task<JSONValue, any Error>] = [:]
    /// Network and console buffers, routes, and emulation overrides.
    var telemetry = PageTelemetry()
    /// The pixel stream of the tab and its newest frame.
    var screencast = ScreencastState()

    public init(
        tabID: TabID,
        targetID: String,
        connection: CDPConnection,
        process: ChildProcess?,
        signals: PageSignalRelay = PageSignalRelay()
    ) {
        self.tabID = tabID
        self.targetID = targetID
        self.connection = connection
        self.process = process
        self.signals = signals
    }

    func noteTargetURL(_ url: String) {
        if !url.isEmpty {
            hintedURL = url
        }
    }

    func currentGeneration() -> Int {
        refs.generation
    }

}

// MARK: - Navigation

extension BrowserPage {
    public func open(_ url: PageURL, timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await ensureAttached()
        return try await dialogAwareNavigation { () async throws(ABError) -> NavigationOutcome in
            try await performOpen(url, timeout: timeout)
        }
    }

    public func back(timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await ensureAttached()
        return try await dialogAwareNavigation { () async throws(ABError) -> NavigationOutcome in
            try await navigateHistory(delta: -1, timeout: timeout)
        }
    }

    public func forward(timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await ensureAttached()
        return try await dialogAwareNavigation { () async throws(ABError) -> NavigationOutcome in
            try await navigateHistory(delta: 1, timeout: timeout)
        }
    }

    public func reload(timeout: Duration = .seconds(30)) async throws(ABError) -> NavigationOutcome {
        try await ensureAttached()
        return try await dialogAwareNavigation { () async throws(ABError) -> NavigationOutcome in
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
    }

    /// The URL of the history entry `delta` steps from the current one, or nil when there is none.
    public func historyEntryURL(delta: Int) async throws(ABError) -> String? {
        try await ensureAttached()
        let history = try await send("Page.getNavigationHistory", sessionID: mainSessionID)
        guard let currentIndex = history["currentIndex"]?.intValue, let entries = history["entries"]?.arrayValue,
            entries.indices.contains(currentIndex + delta)
        else { return nil }
        return entries[currentIndex + delta]["url"]?.stringValue
    }

    /// The main frame URL as last reported by the browser.
    public func lastKnownURL() -> String {
        currentURL
    }

    private func performOpen(_ url: PageURL, timeout: Duration) async throws(ABError) -> NavigationOutcome {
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

    private func navigateHistory(delta: Int, timeout: Duration) async throws(ABError) -> NavigationOutcome {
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

    /// Evaluates `expression` in the main frame's isolated world, or in the page's own world when `world` is
    /// `.main`, which pages can detect.
    public func eval(
        expression: String, world: ScriptWorld = .isolated, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> EvalOutcome {
        try await ensureAttached()
        return try await runDialogAware { () async throws(ABError) -> EvalOutcome in
            try await evaluate(expression, world: world, timeout: timeout)
        } interrupted: { dialog in
            EvalOutcome(
                tab: tabID.rawValue, url: currentURL, generation: refs.generation, value: .null, dialog: dialog,
                world: world)
        }
    }

    private func evaluate(
        _ expression: String, world: ScriptWorld, timeout: Duration
    ) async throws(ABError) -> EvalOutcome {
        let deadline = clock.now + timeout
        let response = try await evaluateInMainFrame(
            expression, world: world, awaitPromise: true, deadline: deadline, what: "eval")
        if let exception = response["exceptionDetails"] {
            let message =
                exception["exception"]?["description"]?.stringValue
                ?? exception["text"]?.stringValue
                ?? "JavaScript evaluation threw an exception"
            throw ABError(.actionFailed, message)
        }
        let value = Self.extractEvalValue(from: response["result"])
        let summary = await readPageSummary()
        return EvalOutcome(
            tab: tabID.rawValue, url: summary.url, generation: refs.generation, value: value, dialog: nil,
            world: world)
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
        // Read right before the capture, so the rects describe the same frame.
        let images = inline ? await imageRects(before: deadline) : nil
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
            base64: inline ? encoded : nil,
            images: images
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
