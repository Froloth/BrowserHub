internal import ABCore

// MARK: - Hit testing

extension PageInspector {
    /// The node Chrome hit-tests at a viewport point of the session's root frame.
    ///
    /// `DOM.getNodeForLocation` reads its coordinates as document coordinates, while every caller holds
    /// viewport coordinates (`DOM.getContentQuads`, pointer events), so the root frame's scroll offset
    /// is added here. Without it a scrolled page hit-tests the wrong node, or none at all.
    static func nodeAtLocation(
        _ point: TargetResolver.Point,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Int? {
        let scroll = try await scrollOffset(sessionID: sessionID, on: page)
        let hit = try await page.sendAllowingRemoteFailure(
            "DOM.getNodeForLocation",
            params: [
                "x": .number((point.x + scroll.x).rounded()),
                "y": .number((point.y + scroll.y).rounded()),
                "includeUserAgentShadowDOM": true
            ],
            sessionID: sessionID
        )
        return hit?["backendNodeId"]?.intValue
    }

    /// The layout-viewport scroll offset of the session's root frame, or zero when Chrome reports none.
    private static func scrollOffset(
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> TargetResolver.Point {
        let metrics = try await page.sendAllowingRemoteFailure("Page.getLayoutMetrics", sessionID: sessionID)
        let viewport = metrics?["cssLayoutViewport"] ?? metrics?["layoutViewport"]
        guard case .number(let pageX)? = viewport?["pageX"], case .number(let pageY)? = viewport?["pageY"] else {
            return TargetResolver.Point(x: 0, y: 0)
        }
        return TargetResolver.Point(x: pageX, y: pageY)
    }

    /// Walks from the hit node up through its shadow hosts, so a hit inside the target's own shadow
    /// tree counts as the target: the inner editor of an `<input>`, the parts of a custom element.
    private static let hitBelongsToTargetScript = """
        function(hit) {
          for (let node = hit; node;) {
            if (node === this || this.contains(node) || node.control === this) return true;
            const root = node.getRootNode();
            node = root instanceof ShadowRoot ? root.host : null;
          }
          return false;
        }
        """

    /// Whether the hit node is the target or a part of it; nil when either node cannot be resolved.
    ///
    /// Both nodes are resolved into the main world first: a `css=` target lives in the isolated world,
    /// and CDP refuses to pass a handle of one world to a function of another.
    static func hit(
        _ hitBackendID: Int,
        belongsTo element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool? {
        let sessionID = element.sessionID
        guard let hitObjectID = try await mainWorldObjectID(hitBackendID, sessionID: sessionID, on: page),
            let targetObjectID = try await mainWorldObjectID(element.backendNodeID, sessionID: sessionID, on: page)
        else {
            return nil
        }
        let matches = try await callElementFunction(
            targetObjectID,
            hitBelongsToTargetScript,
            arguments: [.string(hitObjectID)],
            objectIDArguments: true,
            sessionID: sessionID,
            on: page
        )
        return matches.boolValue == true
    }

    private static func mainWorldObjectID(
        _ backendNodeID: Int,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> String? {
        let resolved = try await page.sendAllowingRemoteFailure(
            "DOM.resolveNode",
            params: ["backendNodeId": .number(Double(backendNodeID))],
            sessionID: sessionID
        )
        return resolved?["object"]?["objectId"]?.stringValue
    }

    private static let fallbackScrollScript = """
        function() {
          if (typeof this.scrollIntoViewIfNeeded === 'function') {
            this.scrollIntoViewIfNeeded(true);
          } else if (typeof this.scrollIntoView === 'function') {
            this.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          }
          return true;
        }
        """

    /// Scrolls `backendNodeID` into view, falling back to synchronous DOM layout scrolling when CDP
    /// `DOM.scrollIntoViewIfNeeded` stalls on an occluded background tab or fails remotely.
    static func scrollNodeIntoView(
        backendNodeID: Int,
        sessionID: String,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let cap = min(deadline, page.clock.now + .milliseconds(400))
        do {
            _ = try await page.sendWithDeadline(cap, what: "scrollIntoView") {
                try await page.send(
                    "DOM.scrollIntoViewIfNeeded",
                    params: ["backendNodeId": .number(Double(backendNodeID))],
                    sessionID: sessionID
                )
            }
            return
        } catch {
            if error.code == .browserCrashed || page.openDialog != nil {
                throw error
            }
        }
        guard let objectID = try await mainWorldObjectID(backendNodeID, sessionID: sessionID, on: page) else {
            return
        }
        let params: JSONValue = [
            "objectId": .string(objectID),
            "functionDeclaration": .string(fallbackScrollScript),
            "returnByValue": true
        ]
        _ = try await page.sendWithDeadline(deadline, what: "fallback scrollIntoView") {
            try await page.sendAllowingRemoteFailure("Runtime.callFunctionOn", params: params, sessionID: sessionID)
                ?? .null
        }
    }
}
