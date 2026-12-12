internal import ABCDP
public import ABCore
internal import Foundation

/// Request interception through the CDP `Fetch` domain, and viewport and user agent emulation through
/// `Emulation`.
///
/// `Fetch` is enabled on the tab's session (pattern `*`) only while the tab has routes, and disabled when
/// the last route goes. While it is enabled, a paused document request whose host the session policy
/// blocks fails before any route is asked.
extension BrowserPage {
    // MARK: - Routes

    public func routes() async throws(ABError) -> [RouteRule] {
        try await ensureAttached()
        return telemetry.routes.rules
    }

    public func addRoute(
        _ pattern: RoutePattern,
        action: RouteAction,
        policy: PolicyEngine
    ) async throws(ABError) -> RouteRule {
        try await ensureAttached()
        telemetry.requestPolicy = policy
        let rule = try telemetry.routes.add(pattern, action: action)
        do throws(ABError) {
            try await syncInterception()
        } catch {
            _ = try? telemetry.routes.remove(id: rule.id)
            throw error
        }
        return rule
    }

    public func removeRoute(id: String) async throws(ABError) -> RouteRule {
        try await ensureAttached()
        let removed = try telemetry.routes.remove(id: id)
        try await syncInterception()
        return removed
    }

    /// Removes every route and turns interception off. Returns how many routes there were.
    public func clearRoutes() async throws(ABError) -> Int {
        try await ensureAttached()
        let count = telemetry.routes.removeAll()
        try await syncInterception()
        return count
    }

    /// Enables `Fetch` when there are routes and it is off, and disables it when there are none and it is on.
    private func syncInterception() async throws(ABError) {
        let wanted = !telemetry.routes.isEmpty
        guard wanted != telemetry.fetchEnabled else { return }
        if wanted {
            _ = try await send(
                "Fetch.enable", params: ["patterns": [["urlPattern": "*"]]], sessionID: mainSessionID)
        } else {
            _ = try await send("Fetch.disable", sessionID: mainSessionID)
        }
        telemetry.fetchEnabled = wanted
    }

    /// Decides a paused request: the policy first for documents, then the first matching route.
    func handlePausedRequest(_ event: CDPEvent) {
        guard let requestID = event.params["requestId"]?.stringValue, let sessionID = event.sessionId else { return }
        let url = event.params["request"]?["url"]?.stringValue ?? ""
        let isDocument = event.params["resourceType"]?.stringValue == "Document"
        let reply: (method: String, params: JSONValue)
        if isDocument, telemetry.requestPolicy.violation(forURL: url) != nil {
            reply = ("Fetch.failRequest", ["requestId": .string(requestID), "errorReason": "BlockedByClient"])
        } else {
            reply = Self.reply(to: requestID, rule: telemetry.routes.decide(url))
        }
        // Fetch commands are answered by the browser, not the renderer, so a dialog does not hold them up.
        Task { [connection] in
            _ = try? await connection.send(reply.method, params: reply.params, sessionID: sessionID)
        }
    }

    private static func reply(to requestID: String, rule: RouteRule?) -> (method: String, params: JSONValue) {
        switch rule?.action {
        case .block:
            return ("Fetch.failRequest", ["requestId": .string(requestID), "errorReason": "BlockedByClient"])
        case .mock(let response):
            var headers: [JSONValue] = [["name": "Content-Type", "value": .string(response.contentType)]]
            headers += response.headers.map { ["name": .string($0.name), "value": .string($0.value)] }
            return (
                "Fetch.fulfillRequest",
                [
                    "requestId": .string(requestID),
                    "responseCode": .number(Double(response.status)),
                    "responseHeaders": .array(headers),
                    "body": .string(Data(response.body.utf8).base64EncodedString())
                ]
            )
        case .continue, nil:
            return ("Fetch.continueRequest", ["requestId": .string(requestID)])
        }
    }

    // MARK: - Emulation

    public func emulateViewport(_ viewport: ViewportOverride) async throws(ABError) -> EmulationState {
        try await ensureAttached()
        _ = try await send(
            "Emulation.setDeviceMetricsOverride",
            params: [
                "width": .number(Double(viewport.width)),
                "height": .number(Double(viewport.height)),
                "deviceScaleFactor": .number(viewport.deviceScaleFactor),
                "mobile": .bool(viewport.mobile)
            ],
            sessionID: mainSessionID)
        telemetry.emulation.viewport = viewport
        return telemetry.emulation
    }

    public func emulateUserAgent(_ userAgent: String) async throws(ABError) -> EmulationState {
        try EmulationState.validateUserAgent(userAgent)
        try await ensureAttached()
        _ = try await send(
            "Emulation.setUserAgentOverride", params: ["userAgent": .string(userAgent)], sessionID: mainSessionID)
        telemetry.emulation.userAgent = userAgent
        return telemetry.emulation
    }

    /// Removes both overrides. Returns how many were active.
    public func resetEmulation() async throws(ABError) -> Int {
        try await ensureAttached()
        let active = telemetry.emulation
        if active.viewport != nil {
            _ = try await send("Emulation.clearDeviceMetricsOverride", sessionID: mainSessionID)
        }
        if active.userAgent != nil {
            // An empty user agent removes the override.
            _ = try await send("Emulation.setUserAgentOverride", params: ["userAgent": ""], sessionID: mainSessionID)
        }
        telemetry.emulation = EmulationState()
        return (active.viewport == nil ? 0 : 1) + (active.userAgent == nil ? 0 : 1)
    }

    public func emulation() -> EmulationState {
        telemetry.emulation
    }
}
