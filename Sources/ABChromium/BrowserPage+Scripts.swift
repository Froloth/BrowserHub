internal import ABCDP
internal import ABCore

/// Script evaluation and element handles. Scripts run in an isolated world: it sees the DOM but not the
/// page's own JavaScript, and leaves nothing the page can observe. The page's main world is an explicit
/// opt-in of `eval` and `wait --fn`.
extension BrowserPage {
    /// Evaluates `expression` in the main frame: in its isolated world unless `world` is `.main`. A
    /// navigation can retire the cached isolated world before its event arrives, so a stale one is made
    /// again once.
    func evaluateInMainFrame(
        _ expression: String,
        world: ScriptWorld = .isolated,
        awaitPromise: Bool = false,
        deadline: ContinuousClock.Instant,
        what: String
    ) async throws(ABError) -> JSONValue {
        var params: [String: JSONValue] = ["expression": .string(expression), "returnByValue": .bool(true)]
        if awaitPromise {
            params["awaitPromise"] = .bool(true)
        }
        let sessionID = mainSessionID
        guard world == .isolated else {
            return try await sendWithDeadline(deadline, what: what) { [self, params] in
                try await self.send("Runtime.evaluate", params: .object(params), sessionID: sessionID)
            }
        }
        let frameID = mainFrameID
        var retried = false
        while true {
            let contextID = try await isolatedContextID(frameID: frameID, sessionID: sessionID)
            params["contextId"] = .number(Double(contextID))
            do {
                return try await sendWithDeadline(deadline, what: what) { [self, params] in
                    try await self.send("Runtime.evaluate", params: .object(params), sessionID: sessionID)
                }
            } catch {
                guard !retried, Self.isStaleContext(error) else { throw error }
                retried = true
                resetIsolatedContext(frameID: frameID)
            }
        }
    }

    /// A string the main frame's isolated world computes, within five seconds.
    func mainFrameString(_ expression: String) async throws(ABError) -> String? {
        let response = try await evaluateInMainFrame(
            expression, deadline: clock.now + .seconds(5), what: "page summary")
        return response["result"]?["value"]?.stringValue
    }

    /// Whether a CDP error says the execution context is gone, as after a navigation.
    static func isStaleContext(_ error: ABError) -> Bool {
        error.message.contains("Cannot find context") || error.message.contains("Execution context was destroyed")
    }

    /// The frame whose document a CDP session shows: the main frame, or the root frame of an
    /// out-of-process frame.
    func rootFrameID(ofSession sessionID: String) -> String? {
        sessionID == mainSessionID ? mainFrameID : oopifTargets[sessionID]?.rootFrameID
    }

    /// A handle on a DOM node in the isolated world of `frameID`, or nil when the node is gone. Element
    /// handles live there so that no reference, function or property of ours enters the page's own world.
    func isolatedObjectID(backendNodeID: Int, frameID: String, sessionID: String) async throws(ABError) -> String? {
        let contextID = try await isolatedContextID(frameID: frameID, sessionID: sessionID)
        let resolved = try await sendAllowingRemoteFailure(
            "DOM.resolveNode",
            params: [
                "backendNodeId": .number(Double(backendNodeID)), "executionContextId": .number(Double(contextID))
            ],
            sessionID: sessionID)
        return resolved?["object"]?["objectId"]?.stringValue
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
