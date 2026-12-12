public import ABCore

/// CDP commands for the `browser` tool's `automated_chrome` engine, which runs BrowserKit's `CDPEngine` on this tab.
extension BrowserPage {
    /// The commands `CDPEngine` sends: reads in its isolated world, trusted input, screenshots, cookies and response
    /// bodies. Anything else is refused, so the tool can neither enable a domain the page can detect nor run script
    /// in the page's own world.
    public static let hostedEngineMethods: Set<String> = [
        "Page.getFrameTree", "Page.createIsolatedWorld", "Page.captureScreenshot", "Runtime.evaluate",
        "Input.dispatchMouseEvent", "Input.dispatchKeyEvent", "Input.insertText", "Network.getCookies",
        "Network.getResponseBody"
    ]

    /// Checks one command of the `automated_chrome` engine before it is sent.
    public static func validateHostedEngineCommand(_ method: String, params: JSONValue) throws(ABError) {
        guard hostedEngineMethods.contains(method) else {
            throw ABError(.invalidArguments, "\(method) is not a command of the automated_chrome engine")
        }
        // Without a context, Runtime.evaluate runs in the page's main world, where the page can see it.
        if method == "Runtime.evaluate", params["contextId"]?.intValue == nil {
            throw ABError(.invalidArguments, "Runtime.evaluate of the automated_chrome engine needs an isolated world")
        }
    }

    /// Sends one command of the `automated_chrome` engine to the tab's main session.
    public func hostedEngineCommand(_ method: String, params: JSONValue) async throws(ABError) -> JSONValue {
        try Self.validateHostedEngineCommand(method, params: params)
        try await ensureAttached()
        return try await send(method, params: params, sessionID: mainSessionID)
    }
}
