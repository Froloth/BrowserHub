internal import ABChromium
internal import ABCore
internal import ABProtocol

/// JavaScript dialog commands and the session policy checks shared by navigation commands.
extension Router {
    func routeDialog(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .dialogStatus:
            let params = try decode(DialogParams.self, from: request)
            let result = try await withPage(
                of: params.session, tab: params.tab, timeout: .seconds(10)
            ) { page async throws(ABError) in
                DialogStatusResult(tab: page.tabID, dialog: try await page.dialogStatus())
            }
            return try reply(request, result)
        case .dialogAccept:
            let params = try decode(DialogAcceptParams.self, from: request)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
            return try reply(
                request,
                try await handleDialog(
                    .accept(promptText: params.text), session: params.session, tab: params.tab, timeout: timeout))
        default:
            let params = try decode(DialogParams.self, from: request)
            return try reply(
                request,
                try await handleDialog(.dismiss, session: params.session, tab: params.tab, timeout: .seconds(10)))
        }
    }

    private func handleDialog(
        _ response: DialogResponse,
        session: SessionID,
        tab: TabID?,
        timeout: Duration
    ) async throws(ABError) -> DialogHandleResult {
        let outcome = try await withPage(of: session, tab: tab, timeout: timeout) { page async throws(ABError) in
            try await page.handleDialog(response, timeout: timeout)
        }
        return DialogHandleResult(
            tab: outcome.tab, handled: outcome.handled, accepted: outcome.accepted, url: outcome.url,
            generation: outcome.generation, dialog: outcome.dialog)
    }

    // MARK: - Session policy

    /// Checks the URL a navigation ended on, after redirects. When the policy blocks it, the tab is moved
    /// to `about:blank` (dismissing a dialog that would stop that) and the command fails with `policy_blocked`.
    static func enforce(_ policy: PolicyEngine, after finalURL: String, on page: BrowserPage) async throws(ABError) {
        guard policy.violation(forURL: finalURL) != nil else { return }
        if (try? await page.dialogStatus()) != nil {
            _ = try? await page.handleDialog(.dismiss, timeout: .seconds(2))
        }
        if let blank = try? PageURL(parsing: "about:blank") {
            _ = try? await page.open(blank, timeout: .seconds(5))
        }
        try policy.checkNavigation(to: finalURL)
    }

    /// Checks the history entry a `back` or `forward` would open before it is opened.
    static func checkHistoryEntry(_ policy: PolicyEngine, delta: Int, on page: BrowserPage) async throws(ABError) {
        guard !policy.config.isPermissive, let url = try await page.historyEntryURL(delta: delta) else { return }
        try policy.checkNavigation(to: url)
    }
}
