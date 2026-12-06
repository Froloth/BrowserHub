internal import ABCore
internal import Foundation

/// Resolves action targets to live DOM elements and checks that they are actionable.
enum TargetResolver {
    struct Point {
        var x: Double
        var y: Double
    }

    struct TargetSpec {
        var target: ActionTarget
        var expectedGeneration: Int?
    }

    struct PreparedTarget {
        var element: BrowserPage.ResolvedElement
        var point: Point?
        var isSelectOption: Bool
    }

    private enum ActionabilityFailure: Error {
        case retry(String)
        case permanent(ABError)
    }

    private enum PrepareAttempt {
        case ready(PreparedTarget)
        case retry(String)
    }

    private static let actionabilityInfoScript = """
        function() {
          if (!this.isConnected) return { connected: false };
          const tag = (this.tagName || '').toUpperCase();
          const disabled = Boolean(
            this.disabled === true ||
            this.getAttribute?.('aria-disabled') === 'true' ||
            (this.closest?.('fieldset:disabled') && !this.closest('legend'))
          );
          const selectDisabled = tag === 'OPTION' ? Boolean(this.closest('select')?.disabled) : false;
          const style = getComputedStyle(this);
          const hiddenStyle = style.visibility === 'hidden' || style.display === 'none';
          const isEditable = Boolean(
            this.isContentEditable ||
            ((tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') && !this.readOnly)
          );
          const readOnly = Boolean(this.readOnly === true);
          return {
            connected: true,
            tag: tag,
            disabled: disabled || selectDisabled,
            hiddenStyle: hiddenStyle,
            isEditable: isEditable,
            readOnly: readOnly
          };
        }
        """

    private static let twoAnimationFramesScript = """
        function() {
          return Promise.race([
            new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true)))),
            new Promise(r => setTimeout(() => r(true), 50))
          ]);
        }
        """

    private static let hitBelongsToTargetScript = """
        function(hit) {
          return this === hit || this.contains(hit)
            || (hit && hit.control === this)
            || (this.shadowRoot && this.shadowRoot.contains(hit));
        }
        """

    // MARK: - Resolution

    static func resolveOnce(
        _ target: ActionTarget,
        expectedGeneration: Int?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> BrowserPage.ResolvedElement? {
        switch target {
        case .elementRef(let number):
            try await resolveRef(number, expectedGeneration: expectedGeneration, on: page)
        case .css(let selector):
            try await resolveCSS(selector, on: page)
        case .text, .role:
            try await SelectorResolver.resolveFirst(target, on: page)
        }
    }

    private static func resolveRef(
        _ number: Int,
        expectedGeneration: Int?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> BrowserPage.ResolvedElement {
        let refTarget = try page.refs.resolve(.element(number), expectedGeneration: expectedGeneration)
        guard page.frameDocuments[refTarget.key.document.frameID] == refTarget.key.document,
            let sessionID = page.frameSessions[refTarget.key.document.frameID]
        else {
            throw staleRefError(refTarget.ref, generation: page.refs.generation)
        }
        guard let resolved = try await page.sendAllowingRemoteFailure(
            "DOM.resolveNode",
            params: ["backendNodeId": .number(Double(refTarget.key.backendNodeID))],
            sessionID: sessionID
        ),
            let objectID = resolved["object"]?["objectId"]?.stringValue
        else {
            throw staleRefError(refTarget.ref, generation: page.refs.generation)
        }
        let connected = try await PageInspector.callElementFunction(
            objectID, "function() { return this.isConnected === true; }", sessionID: sessionID, on: page)
        guard connected.boolValue == true else {
            throw staleRefError(refTarget.ref, generation: page.refs.generation)
        }
        return BrowserPage.ResolvedElement(
            backendNodeID: refTarget.key.backendNodeID,
            objectID: objectID,
            sessionID: sessionID,
            frameID: refTarget.key.document.frameID
        )
    }

    private static func resolveCSS(
        _ selector: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> BrowserPage.ResolvedElement? {
        let contextID = try await page.isolatedContextID(frameID: page.mainFrameID, sessionID: page.mainSessionID)
        let evalRes = try await page.send(
            "Runtime.evaluate",
            params: [
                "expression": .string("document.querySelector(\(PageInspector.jsString(selector)))"),
                "contextId": .number(Double(contextID)),
                "returnByValue": false
            ],
            sessionID: page.mainSessionID
        )
        guard let object = evalRes["result"],
            object["subtype"]?.stringValue != "null",
            object["type"]?.stringValue != "undefined",
            let objectID = object["objectId"]?.stringValue
        else {
            return nil
        }
        guard let described = try await page.sendAllowingRemoteFailure(
            "DOM.describeNode", params: ["objectId": .string(objectID)], sessionID: page.mainSessionID),
            let backendID = described["node"]?["backendNodeId"]?.intValue
        else {
            return nil
        }
        return BrowserPage.ResolvedElement(
            backendNodeID: backendID,
            objectID: objectID,
            sessionID: page.mainSessionID,
            frameID: page.mainFrameID
        )
    }

    static func staleRefError(_ ref: Ref, generation: Int) -> ABError {
        ABError(
            .staleRef,
            "\(ref) is no longer attached to the document",
            hint: "run `snapshot` and use a ref from its output",
            details: ["ref": .string(ref.description), "generation": .number(Double(generation))]
        )
    }

}

// MARK: - Actionability

extension TargetResolver {

    static func prepareActionableTarget(
        _ spec: TargetSpec,
        requirement: ActionabilityRequirement,
        scrollIntoView: Bool,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) -> PreparedTarget {
        if case .css(let selector) = spec.target {
            try await PageInspector.assertValidCSSSelector(
                selector, sessionID: page.mainSessionID, frameID: page.mainFrameID, on: page)
        }

        var lastRetryReason = "target did not become actionable"
        var lastWasMissing = false

        while true {
            if let element = try await resolveOnce(spec.target, expectedGeneration: spec.expectedGeneration, on: page) {
                lastWasMissing = false
                switch try await attemptPrepare(
                    element, requirement: requirement, scrollIntoView: scrollIntoView, on: page) {
                case .ready(let prepared):
                    return prepared
                case .retry(let reason):
                    lastRetryReason = reason
                }
            } else {
                lastWasMissing = true
                lastRetryReason = "no element matches \(spec.target)"
            }

            if page.clock.now >= deadline {
                throw ABError(
                    lastWasMissing ? .targetNotFound : .actionFailed,
                    lastRetryReason,
                    details: ["target": .string(spec.target.description)]
                )
            }
            try? await page.clock.sleep(for: .milliseconds(40))
        }
    }

    private static func attemptPrepare(
        _ element: BrowserPage.ResolvedElement,
        requirement: ActionabilityRequirement,
        scrollIntoView: Bool,
        on page: isolated BrowserPage
    ) async throws(ABError) -> PrepareAttempt {
        do {
            let prepared = try await checkAndPrepareElement(
                element, requirement: requirement, scrollIntoView: scrollIntoView, on: page)
            return .ready(prepared)
        } catch ActionabilityFailure.permanent(let error) {
            throw error
        } catch ActionabilityFailure.retry(let reason) {
            return .retry(reason)
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.engineError, "\(error)")
        }
    }

    private static func checkAndPrepareElement(
        _ element: BrowserPage.ResolvedElement,
        requirement: ActionabilityRequirement,
        scrollIntoView: Bool,
        on page: isolated BrowserPage
    ) async throws -> PreparedTarget {
        let info = try await PageInspector.callElementFunction(
            element.objectID, actionabilityInfoScript, sessionID: element.sessionID, on: page)
        if try isSelectOption(info: info, requirement: requirement) {
            return PreparedTarget(element: element, point: nil, isSelectOption: true)
        }

        if scrollIntoView {
            // Scroll ancestor OOPIF owners first, then the target inside its own frame.
            try await PageInspector.scrollAncestorFrames(forSession: element.sessionID, on: page)
            _ = try await page.sendAllowingRemoteFailure(
                "DOM.scrollIntoViewIfNeeded",
                params: ["backendNodeId": .number(Double(element.backendNodeID))],
                sessionID: element.sessionID
            )
        }

        if requirement != .clickable {
            // Editable and focusable targets do not require a full hit-test unless checking layout presence;
            // still verify layout box exists for visible inputs.
            guard try await PageInspector.contentCenter(
                backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page) != nil
            else {
                throw ActionabilityFailure.retry("element is not visible")
            }
            return PreparedTarget(element: element, point: nil, isSelectOption: false)
        }

        let point = try await stableClickPoint(of: element, on: page)
        return PreparedTarget(element: element, point: point, isSelectOption: false)
    }

    /// Applies the state checks from `actionabilityInfoScript`.
    /// Returns `true` when the target is an `<option>` that is clicked through its parent `<select>`.
    private static func isSelectOption(info: JSONValue, requirement: ActionabilityRequirement) throws -> Bool {
        guard info["connected"]?.boolValue == true else {
            throw ActionabilityFailure.retry("element disconnected from DOM")
        }
        if info["disabled"]?.boolValue == true {
            throw ActionabilityFailure.retry("element is disabled")
        }
        if requirement == .editable, info["isEditable"]?.boolValue != true {
            let reason = info["readOnly"]?.boolValue == true ? "element is read-only" : "element is not editable"
            throw ActionabilityFailure.permanent(ABError(.actionFailed, reason))
        }
        if requirement == .clickable, info["tag"]?.stringValue == "OPTION" {
            return true
        }
        if info["hiddenStyle"]?.boolValue == true {
            throw ActionabilityFailure.retry("element is hidden")
        }
        return false
    }

    private static func stableClickPoint(
        of element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws -> Point {
        guard let first = try await PageInspector.contentCenter(
            backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page)
        else {
            throw ActionabilityFailure.retry("element has no visible layout box")
        }
        // Wait two animation frames and verify the target is stable;
        // cap wait so headless idle BeginFrame throttling cannot stall.
        _ = try? await PageInspector.callElementFunction(
            element.objectID,
            twoAnimationFramesScript,
            awaitPromise: true,
            sessionID: element.sessionID,
            on: page
        )
        guard let second = try await PageInspector.contentCenter(
            backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page)
        else {
            throw ActionabilityFailure.retry("element lost its layout box")
        }
        guard abs(first.x - second.x) < 1.0 && abs(first.y - second.y) < 1.0 else {
            throw ActionabilityFailure.retry("element position is still moving")
        }

        try await verifyHitTest(element: element, localPoint: second, on: page)
        return second
    }

    // MARK: - Hit testing

    private static func verifyHitTest(
        element: BrowserPage.ResolvedElement,
        localPoint: Point,
        on page: isolated BrowserPage
    ) async throws {
        let sessionID = element.sessionID
        guard let hitBackendID = try await PageInspector.nodeAtLocation(localPoint, sessionID: sessionID, on: page)
        else {
            throw ActionabilityFailure.retry("hit test found no node at target location")
        }
        if hitBackendID != element.backendNodeID {
            try await verifyHitBelongsToTarget(hitBackendID: hitBackendID, element: element, on: page)
        }

        // For elements inside a cross-site iframe, verify the top-level page does not cover the iframe
        // at the click point.
        guard sessionID != page.mainSessionID else { return }
        let globalPoint = try await PageInspector.mainViewportPoint(from: localPoint, inSession: sessionID, on: page)
        guard let topOwnerID = try await PageInspector.topLevelOwnerBackendID(forSession: sessionID, on: page),
            try await PageInspector.nodeAtLocation(globalPoint, sessionID: page.mainSessionID, on: page) == topOwnerID
        else {
            throw ActionabilityFailure.retry("iframe target is covered on the main page")
        }
    }

    private static func verifyHitBelongsToTarget(
        hitBackendID: Int,
        element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws {
        let hitResolved = try await page.sendAllowingRemoteFailure(
            "DOM.resolveNode",
            params: ["backendNodeId": .number(Double(hitBackendID))],
            sessionID: element.sessionID
        )
        guard let hitObjectID = hitResolved?["object"]?["objectId"]?.stringValue else {
            throw ActionabilityFailure.retry("another element intercepts pointer events")
        }
        let matches = try await PageInspector.callElementFunction(
            element.objectID,
            hitBelongsToTargetScript,
            arguments: [.string(hitObjectID)],
            objectIDArguments: true,
            sessionID: element.sessionID,
            on: page
        )
        if matches.boolValue != true {
            throw ActionabilityFailure.retry("element is obscured by another element")
        }
    }
}
