internal import ABCDP
public import ABCore

/// JavaScript dialog tracking and the liveness rule built on it.
///
/// While a dialog is open, Chrome does not answer most commands of the renderer that opened it. So a
/// dialog that opens cancels every renderer command in flight, every later renderer command fails at once
/// until the dialog is answered, and a command that opened the dialog returns with the dialog in its outcome
/// instead of waiting for its deadline.
extension BrowserPage {
    struct OpenDialog {
        var dialog: PendingDialog
        var sessionID: String
    }

    // MARK: - Public commands

    /// The dialog that blocks this tab, or nil.
    public func dialogStatus() async throws(ABError) -> PendingDialog? {
        try await ensureAttached()
        return openDialog?.dialog
    }

    /// Accepts or dismisses the open dialog, then waits briefly for a navigation it starts.
    public func handleDialog(
        _ response: DialogResponse,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> DialogHandleOutcome {
        try await ensureAttached()
        guard let open = openDialog else {
            throw ABError(
                .targetNotFound, "no JavaScript dialog is open in \(tabID)",
                hint: "run `froloth-browser dialog status`", details: ["tab": .string(tabID.rawValue)])
        }
        try response.validate(for: open.dialog)
        let deadline = clock.now + timeout
        let sequence = dialogSequence
        let preLoaderID = mainLoaderID
        var params: [String: JSONValue] = ["accept": .bool(response.accepts)]
        // Accepting a prompt without text submits its prefilled answer, as pressing OK does.
        if case .accept(let promptText) = response, let answer = promptText ?? open.dialog.defaultPrompt {
            params["promptText"] = .string(answer)
        }
        let request = JSONValue.object(params)
        _ = try await sendWithDeadline(deadline, what: "dialog") { [self] in
            try await self.send("Page.handleJavaScriptDialog", params: request, sessionID: open.sessionID)
        }
        if dialogSequence == sequence {
            openDialog = nil
        }
        try? await waitForActionSettle(preMainLoaderID: preLoaderID, deadline: deadline)
        let summary = await readPageSummary()
        return DialogHandleOutcome(
            tab: tabID, handled: open.dialog, accepted: response.accepts, url: summary.url,
            generation: refs.generation, dialog: openDialog?.dialog)
    }

    // MARK: - Dialog-aware commands

    /// Runs `body`. When a dialog opened while it ran and `body` failed because of it, returns
    /// `interrupted(dialog)` instead of the error. A successful outcome reports a dialog that is still open.
    func runDialogAware<Outcome: DialogReporting>(
        _ body: () async throws(ABError) -> Outcome,
        interrupted: (PendingDialog) async -> Outcome
    ) async throws(ABError) -> Outcome {
        let sequence = dialogSequence
        do {
            var outcome = try await body()
            outcome.dialog = openDialog?.dialog
            return outcome
        } catch {
            guard dialogSequence != sequence, let dialog = openDialog?.dialog else { throw error }
            return await interrupted(dialog)
        }
    }

    func dialogAwareNavigation(
        _ body: () async throws(ABError) -> NavigationOutcome
    ) async throws(ABError) -> NavigationOutcome {
        let preURL = currentURL
        let preGeneration = refs.generation
        return try await runDialogAware(body) { dialog in
            NavigationOutcome(
                tab: tabID.rawValue, url: currentURL, title: "", generation: refs.generation,
                navigated: currentURL != preURL || refs.generation != preGeneration, dialog: dialog)
        }
    }

    // MARK: - Renderer commands

    /// Commands the browser process answers while a dialog blocks the renderer.
    static func isDialogSafe(_ method: String) -> Bool {
        method == "Page.handleJavaScriptDialog" || method.hasPrefix("Target.") || method.hasPrefix("Browser.")
            || method.hasPrefix("Network.") || method.hasPrefix("Storage.")
    }

    /// Fails at once when a dialog blocks the renderer that would answer `method`.
    func checkDialog(before method: String) throws(ABError) {
        guard let openDialog, !Self.isDialogSafe(method) else { return }
        throw dialogBlockedError(openDialog.dialog)
    }

    /// The error for a command that a dialog stopped, or nil when no dialog is open.
    func dialogInterruption() -> ABError? {
        openDialog.map { dialogBlockedError($0.dialog) }
    }

    /// Sends a command that a dialog opening in the meantime cancels.
    func interruptibleSend(_ method: String, params: JSONValue?, sessionID: String?) async throws -> JSONValue {
        guard !Self.isDialogSafe(method) else {
            return try await connection.send(method, params: params, sessionID: sessionID)
        }
        nextInFlightID += 1
        let id = nextInFlightID
        let task = Task { [connection] in
            try await connection.send(method, params: params, sessionID: sessionID)
        }
        inFlightSends[id] = task
        defer { inFlightSends[id] = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - Events

    func handleDialogEvent(_ event: CDPEvent) {
        let sessionID = event.sessionId ?? mainSessionID
        if event.method == "Page.javascriptDialogClosed" {
            if openDialog?.sessionID == sessionID {
                openDialog = nil
            }
            return
        }
        let kind = DialogKind(rawValue: event.params["type"]?.stringValue ?? "") ?? .alert
        let dialog = PendingDialog(
            kind: kind,
            message: event.params["message"]?.stringValue ?? "",
            defaultPrompt: kind == .prompt ? event.params["defaultPrompt"]?.stringValue ?? "" : nil,
            url: event.params["url"]?.stringValue ?? currentURL)
        openDialog = OpenDialog(dialog: dialog, sessionID: sessionID)
        dialogSequence += 1
        for task in inFlightSends.values {
            task.cancel()
        }
    }

    /// Forgets a dialog whose frame target went away without a close event.
    func dropDialog(ofSession sessionID: String) {
        if openDialog?.sessionID == sessionID {
            openDialog = nil
        }
    }

    private func dialogBlockedError(_ dialog: PendingDialog) -> ABError {
        ABError(
            .actionFailed, "a JavaScript \(dialog.kind.rawValue) dialog is open in \(tabID) and blocks the page",
            hint: "run `froloth-browser dialog accept` or `froloth-browser dialog dismiss`",
            details: ["tab": .string(tabID.rawValue), "dialog": .string(dialog.kind.rawValue)])
    }
}
