internal import ABCDP
internal import ABCore
internal import Foundation

/// Executes planned actions, wait conditions, and property reads against a `BrowserPage`.
enum ActionExecutor {
    private struct Point {
        var x: Double
        var y: Double
    }

    private enum ActionabilityFailure: Error {
        case retry(String)
        case permanent(ABError)
    }

    static func execute(
        _ steps: [ActionStep],
        includeSnapshot: Bool,
        timeout: Duration,
        on page: isolated BrowserPage
    ) async throws(ABError) -> ActionOutcome {
        let deadline = page.clock.now + timeout
        let preGen = page.refs.generation
        let preURL = page.currentURL
        let preMainLoaderID = page.mainLoaderID
        let preLoadCount = page.loadCounter
        let preDOMSeq = await readDOMSequence(frameID: page.mainFrameID, sessionID: page.mainSessionID, on: page)

        var targetStep: (target: ActionTarget, expectedGeneration: Int?)?
        var resolvedElement: BrowserPage.ResolvedElement?
        var clickPoint: Point?
        var isSelectOptionClick = false
        var targetDOMSeqBefore: Int?
        var shouldScrollIntoView = false

        for step in steps {
            switch step {
            case .resolve(let target, let expectedGeneration):
                targetStep = (target, expectedGeneration)
            case .scrollIntoView:
                shouldScrollIntoView = true
            case .requireActionable(let req):
                guard let targetSpec = targetStep else {
                    throw ABError(.internalError, "action plan missing target before actionability check")
                }
                let prepared = try await prepareActionableTarget(
                    target: targetSpec.target,
                    expectedGeneration: targetSpec.expectedGeneration,
                    requirement: req,
                    scrollIntoView: shouldScrollIntoView,
                    deadline: deadline,
                    on: page
                )
                shouldScrollIntoView = false
                resolvedElement = prepared.element
                clickPoint = prepared.point
                isSelectOptionClick = prepared.isSelectOption
                targetDOMSeqBefore = await readDOMSequence(
                    frameID: prepared.element.frameID, sessionID: prepared.element.sessionID, on: page)

            case .mouseClick(let button, let count):
                guard let element = resolvedElement else {
                    throw ABError(.internalError, "mouseClick step missing resolved element")
                }
                if isSelectOptionClick {
                    try await selectOptionElement(element, on: page)
                } else {
                    guard let point = clickPoint else {
                        throw ABError(.actionFailed, "target has no clickable viewport coordinates")
                    }
                    try await dispatchMouseClick(
                        point: point, button: button, count: count, sessionID: element.sessionID, on: page)
                }

            case .clearAndFill(let value):
                guard let element = resolvedElement else {
                    throw ABError(.internalError, "clearAndFill step missing resolved element")
                }
                try await clearAndFill(element, value: value, on: page)

            case .typeText(let text):
                guard let element = resolvedElement else {
                    throw ABError(.internalError, "typeText step missing resolved element")
                }
                try await typeText(text, into: element, on: page)

            case .dispatchKey(let keyPress):
                if let element = resolvedElement {
                    _ = try await page.send(
                        "DOM.focus", params: ["backendNodeId": .number(Double(element.backendNodeID))],
                        sessionID: element.sessionID)
                }
                let sessionID = resolvedElement?.sessionID ?? page.mainSessionID
                try await dispatchKeyPress(keyPress, sessionID: sessionID, on: page)

            case .settle:
                try await page.waitForActionSettle(
                    preMainLoaderID: preMainLoaderID, preLoadCount: preLoadCount, deadline: deadline)
            }
        }

        await page.waitForPendingOOPIFs(until: deadline)
        let summary = try await page.readPageSummary()
        let navigated = page.refs.generation != preGen || summary.url != preURL
        let postMainDOMSeq = await readDOMSequence(frameID: page.mainFrameID, sessionID: page.mainSessionID, on: page)
        var targetMutated = false
        if let element = resolvedElement, element.frameID != page.mainFrameID,
            let before = targetDOMSeqBefore,
            let after = await readDOMSequence(frameID: element.frameID, sessionID: element.sessionID, on: page)
        {
            targetMutated = after != before
        }
        let domChanged = navigated || targetMutated || (preDOMSeq != nil && postMainDOMSeq != preDOMSeq)

        let postSnapshot: Snapshot? = includeSnapshot ? try await page.snapshot(mode: .interactive) : nil
        return ActionOutcome(
            tab: page.tabID.rawValue,
            url: summary.url,
            generation: page.refs.generation,
            navigated: navigated,
            domChanged: domChanged,
            snapshot: postSnapshot
        )
    }

    static func wait(
        _ spec: WaitSpec,
        timeout: Duration,
        on page: isolated BrowserPage
    ) async throws(ABError) -> WaitOutcome {
        let deadline = page.clock.now + timeout
        if let target = spec.target, case .css(let selector) = target {
            try await assertValidCSSSelector(selector, sessionID: page.mainSessionID, frameID: page.mainFrameID, on: page)
        }

        while true {
            if try await isWaitSatisfied(spec, deadline: deadline, on: page) {
                let summary = try await page.readPageSummary()
                return WaitOutcome(
                    tab: page.tabID.rawValue, url: summary.url, generation: page.refs.generation, matched: true)
            }
            guard page.clock.now < deadline else {
                throw ABError(.timeout, "wait condition was not met within \(timeout)", retryable: true)
            }
            try? await page.clock.sleep(for: .milliseconds(50))
        }
    }

    static func getProperty(
        _ property: PageProperty,
        target: ActionTarget?,
        attribute: String?,
        expectedGeneration: Int?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> PropertyOutcome {
        let summary = try await page.readPageSummary()
        let value: JSONValue
        switch property {
        case .url:
            value = .string(summary.url)
        case .title:
            value = .string(summary.title)
        case .count:
            guard case .css(let selector) = target else {
                throw ABError(.invalidArguments, "getting count requires a css= selector")
            }
            try await assertValidCSSSelector(selector, sessionID: page.mainSessionID, frameID: page.mainFrameID, on: page)
            let contextID = try await page.isolatedContextID(frameID: page.mainFrameID, sessionID: page.mainSessionID)
            let countRes = try await page.send(
                "Runtime.evaluate",
                params: [
                    "expression": .string("document.querySelectorAll(\(jsString(selector))).length"),
                    "contextId": .number(Double(contextID)),
                    "returnByValue": true,
                ],
                sessionID: page.mainSessionID
            )
            let count = countRes["result"]?["value"]?.intValue ?? 0
            value = .number(Double(count))

        case .text, .value, .html, .attr:
            guard let target else {
                throw ABError(.invalidArguments, "getting \(property.rawValue) requires a target")
            }
            guard let element = try await resolveOnce(target, expectedGeneration: expectedGeneration, on: page) else {
                throw ABError(
                    .targetNotFound,
                    "no element matches \(target)",
                    details: ["target": .string(target.description)]
                )
            }
            switch property {
            case .text:
                value = try await callElementFunction(
                    element.objectID, "function() { return this.textContent ?? ''; }", sessionID: element.sessionID, on: page)
            case .html:
                try await assertNotPassword(element, target: target, on: page)
                value = try await callElementFunction(
                    element.objectID,
                    """
                    function() {
                      const clone = this.cloneNode(true);
                      const redact = (el) => {
                        if (el && (el.tagName || '').toUpperCase() === 'INPUT'
                            && (el.getAttribute('type') || '').toLowerCase() === 'password') {
                          el.removeAttribute('value');
                        }
                      };
                      redact(clone);
                      clone.querySelectorAll?.('input').forEach(redact);
                      return clone.outerHTML ?? '';
                    }
                    """,
                    sessionID: element.sessionID,
                    on: page
                )
            case .value:
                try await assertNotPassword(element, target: target, on: page)
                value = try await callElementFunction(
                    element.objectID,
                    "function() { return this.value !== undefined && this.value !== null ? String(this.value) : null; }",
                    sessionID: element.sessionID,
                    on: page
                )
            case .attr:
                let attrName = attribute ?? ""
                if attrName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "value" {
                    try await assertNotPassword(element, target: target, on: page)
                }
                value = try await callElementFunction(
                    element.objectID,
                    "function(name) { return this.getAttribute ? this.getAttribute(name) : null; }",
                    arguments: [.string(attrName)],
                    sessionID: element.sessionID,
                    on: page
                )
            case .url, .title, .count:
                value = .null
            }
        }
        return PropertyOutcome(
            tab: page.tabID.rawValue, url: summary.url, generation: page.refs.generation, property: property, value: value)
    }

    // MARK: - Target resolution & actionability

    private static func assertNotPassword(
        _ element: BrowserPage.ResolvedElement,
        target: ActionTarget,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        switch try await page.passwordElementState(backendNodeID: element.backendNodeID, sessionID: element.sessionID) {
        case .password:
            throw ABError(
                .policyBlocked,
                "password values are never emitted",
                details: ["target": .string(target.description)]
            )
        case .unknown:
            if case .elementRef(let number) = target {
                throw Self.staleRefError(.element(number), generation: page.refs.generation)
            }
            throw ABError(
                .targetNotFound,
                "no element matches \(target)",
                details: ["target": .string(target.description)]
            )
        case .notPassword:
            return
        }
    }

    private struct PreparedTarget {
        var element: BrowserPage.ResolvedElement
        var point: Point?
        var isSelectOption: Bool
    }

    private static func prepareActionableTarget(
        target: ActionTarget,
        expectedGeneration: Int?,
        requirement: ActionabilityRequirement,
        scrollIntoView: Bool,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) -> PreparedTarget {
        if case .css(let selector) = target {
            try await assertValidCSSSelector(selector, sessionID: page.mainSessionID, frameID: page.mainFrameID, on: page)
        }

        var lastRetryReason = "target did not become actionable"
        var lastWasMissing = false

        while true {
            let resolved = try await resolveOnce(target, expectedGeneration: expectedGeneration, on: page)
            if let element = resolved {
                lastWasMissing = false
                do {
                    return try await checkAndPrepareElement(
                        element, requirement: requirement, scrollIntoView: scrollIntoView, on: page)
                } catch ActionabilityFailure.permanent(let error) {
                    throw error
                } catch ActionabilityFailure.retry(let reason) {
                    lastRetryReason = reason
                } catch let error as ABError {
                    throw error
                } catch {
                    throw ABError(.engineError, "\(error)")
                }
            } else {
                lastWasMissing = true
                lastRetryReason = "no element matches \(target)"
            }

            if page.clock.now >= deadline {
                if lastWasMissing {
                    throw ABError(
                        .targetNotFound,
                        lastRetryReason,
                        details: ["target": .string(target.description)]
                    )
                }
                throw ABError(
                    .actionFailed,
                    lastRetryReason,
                    details: ["target": .string(target.description)]
                )
            }
            try? await page.clock.sleep(for: .milliseconds(40))
        }
    }

    private static func resolveOnce(
        _ target: ActionTarget,
        expectedGeneration: Int?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> BrowserPage.ResolvedElement? {
        switch target {
        case .elementRef(let number):
            let refTarget = try page.refs.resolve(.element(number), expectedGeneration: expectedGeneration)
            guard page.frameDocuments[refTarget.key.document.frameID] == refTarget.key.document,
                let sessionID = page.frameSessions[refTarget.key.document.frameID]
            else {
                throw Self.staleRefError(refTarget.ref, generation: page.refs.generation)
            }
            guard let resolved = try await page.sendAllowingRemoteFailure(
                "DOM.resolveNode",
                params: ["backendNodeId": .number(Double(refTarget.key.backendNodeID))],
                sessionID: sessionID
            ),
                let objectID = resolved["object"]?["objectId"]?.stringValue
            else {
                throw Self.staleRefError(refTarget.ref, generation: page.refs.generation)
            }
            let connected = try await callElementFunction(
                objectID, "function() { return this.isConnected === true; }", sessionID: sessionID, on: page)
            guard connected.boolValue == true else {
                throw Self.staleRefError(refTarget.ref, generation: page.refs.generation)
            }
            return BrowserPage.ResolvedElement(
                backendNodeID: refTarget.key.backendNodeID,
                objectID: objectID,
                sessionID: sessionID,
                frameID: refTarget.key.document.frameID
            )

        case .css(let selector):
            let contextID = try await page.isolatedContextID(frameID: page.mainFrameID, sessionID: page.mainSessionID)
            let evalRes = try await page.send(
                "Runtime.evaluate",
                params: [
                    "expression": .string("document.querySelector(\(jsString(selector)))"),
                    "contextId": .number(Double(contextID)),
                    "returnByValue": false,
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
    }

    private static func checkAndPrepareElement(
        _ element: BrowserPage.ResolvedElement,
        requirement: ActionabilityRequirement,
        scrollIntoView: Bool,
        on page: isolated BrowserPage
    ) async throws -> PreparedTarget {
        let info = try await callElementFunction(
            element.objectID,
            """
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
            """,
            sessionID: element.sessionID,
            on: page
        )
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
            return PreparedTarget(element: element, point: nil, isSelectOption: true)
        }
        if info["hiddenStyle"]?.boolValue == true {
            throw ActionabilityFailure.retry("element is hidden")
        }

        if scrollIntoView {
            // Scroll ancestor OOPIF owners first, then the target inside its own frame.
            try await scrollAncestorFrames(forSession: element.sessionID, on: page)
            _ = try await page.sendAllowingRemoteFailure(
                "DOM.scrollIntoViewIfNeeded",
                params: ["backendNodeId": .number(Double(element.backendNodeID))],
                sessionID: element.sessionID
            )
        }

        if requirement != .clickable {
            // Editable and focusable targets do not require a full hit-test unless checking layout presence;
            // still verify layout box exists for visible inputs.
            guard let _ = try await contentCenter(backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page)
            else {
                throw ActionabilityFailure.retry("element is not visible")
            }
            return PreparedTarget(element: element, point: nil, isSelectOption: false)
        }

        guard let first = try await contentCenter(backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page)
        else {
            throw ActionabilityFailure.retry("element has no visible layout box")
        }
        // Wait two animation frames and verify the target is stable; cap wait so headless idle BeginFrame throttling cannot stall.
        _ = try? await callElementFunction(
            element.objectID,
            """
            function() {
              return Promise.race([
                new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true)))),
                new Promise(r => setTimeout(() => r(true), 50))
              ]);
            }
            """,
            awaitPromise: true,
            sessionID: element.sessionID,
            on: page
        )
        guard let second = try await contentCenter(backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page)
        else {
            throw ActionabilityFailure.retry("element lost its layout box")
        }
        guard abs(first.x - second.x) < 1.0 && abs(first.y - second.y) < 1.0 else {
            throw ActionabilityFailure.retry("element position is still moving")
        }

        try await verifyHitTest(element: element, localPoint: second, on: page)
        return PreparedTarget(element: element, point: second, isSelectOption: false)
    }

    private static func contentCenter(
        backendNodeID: Int,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Point? {
        if let quadsResult = try await page.sendAllowingRemoteFailure(
            "DOM.getContentQuads",
            params: ["backendNodeId": .number(Double(backendNodeID))],
            sessionID: sessionID
        ),
            let quads = quadsResult["quads"]?.arrayValue,
            let first = quads.first?.arrayValue,
            first.count == 8
        {
            let xs = [first[0], first[2], first[4], first[6]].compactMap(numericDouble)
            let ys = [first[1], first[3], first[5], first[7]].compactMap(numericDouble)
            if xs.count == 4, ys.count == 4 {
                let width = (xs.max() ?? 0) - (xs.min() ?? 0)
                let height = (ys.max() ?? 0) - (ys.min() ?? 0)
                if width > 0 && height > 0 {
                    return Point(x: xs.reduce(0, +) / 4.0, y: ys.reduce(0, +) / 4.0)
                }
            }
        }
        return nil
    }

    private static func verifyHitTest(
        element: BrowserPage.ResolvedElement,
        localPoint: Point,
        on page: isolated BrowserPage
    ) async throws {
        guard let hit = try await page.sendAllowingRemoteFailure(
            "DOM.getNodeForLocation",
            params: [
                "x": .number(Double(Int(localPoint.x.rounded()))),
                "y": .number(Double(Int(localPoint.y.rounded()))),
                "includeUserAgentShadowDOM": true,
            ],
            sessionID: element.sessionID
        ),
            let hitBackendID = hit["backendNodeId"]?.intValue
        else {
            throw ActionabilityFailure.retry("hit test found no node at target location")
        }
        if hitBackendID != element.backendNodeID {
            let hitResolved = try await page.sendAllowingRemoteFailure(
                "DOM.resolveNode",
                params: ["backendNodeId": .number(Double(hitBackendID))],
                sessionID: element.sessionID
            )
            guard let hitObjectID = hitResolved?["object"]?["objectId"]?.stringValue else {
                throw ActionabilityFailure.retry("another element intercepts pointer events")
            }
            let matches = try await callElementFunction(
                element.objectID,
                """
                function(hit) {
                  return this === hit || this.contains(hit)
                    || (hit && hit.control === this)
                    || (this.shadowRoot && this.shadowRoot.contains(hit));
                }
                """,
                arguments: [.string(hitObjectID)],
                objectIDArguments: true,
                sessionID: element.sessionID,
                on: page
            )
            if matches.boolValue != true {
                throw ActionabilityFailure.retry("element is obscured by another element")
            }
        }

        // For elements inside a cross-site iframe, verify the top-level page does not cover the iframe at the click point.
        if element.sessionID != page.mainSessionID {
            let globalPoint = try await mainViewportPoint(from: localPoint, inSession: element.sessionID, on: page)
            guard let topOwnerID = try await topLevelOwnerBackendID(forSession: element.sessionID, on: page),
                let topHit = try await page.sendAllowingRemoteFailure(
                    "DOM.getNodeForLocation",
                    params: [
                        "x": .number(Double(Int(globalPoint.x.rounded()))),
                        "y": .number(Double(Int(globalPoint.y.rounded()))),
                        "includeUserAgentShadowDOM": true,
                    ],
                    sessionID: page.mainSessionID
                ),
                topHit["backendNodeId"]?.intValue == topOwnerID
            else {
                throw ActionabilityFailure.retry("iframe target is covered on the main page")
            }
        }
    }

    private static func scrollAncestorFrames(forSession sessionID: String, on page: isolated BrowserPage) async throws(ABError) {
        var chain: [(parentSessionID: String, ownerBackendID: Int)] = []
        var cursor = sessionID
        while let info = page.oopifTargets[cursor], let rootFID = info.rootFrameID {
            if let owner = try await page.sendAllowingRemoteFailure(
                "DOM.getFrameOwner",
                params: ["frameId": .string(rootFID)],
                sessionID: info.parentSessionID
            ),
                let ownerBackendID = owner["backendNodeId"]?.intValue
            {
                chain.append((info.parentSessionID, ownerBackendID))
            }
            cursor = info.parentSessionID
        }
        for (parentSID, ownerBackendID) in chain.reversed() {
            _ = try await page.sendAllowingRemoteFailure(
                "DOM.scrollIntoViewIfNeeded",
                params: ["backendNodeId": .number(Double(ownerBackendID))],
                sessionID: parentSID
            )
        }
    }

    private static func topLevelOwnerBackendID(forSession sessionID: String, on page: isolated BrowserPage) async throws(ABError) -> Int? {
        var cursor = sessionID
        var topBackendID: Int?
        while let info = page.oopifTargets[cursor], let rootFID = info.rootFrameID {
            if let owner = try await page.sendAllowingRemoteFailure(
                "DOM.getFrameOwner",
                params: ["frameId": .string(rootFID)],
                sessionID: info.parentSessionID
            ),
                let bid = owner["backendNodeId"]?.intValue
            {
                topBackendID = bid
            }
            cursor = info.parentSessionID
        }
        return topBackendID
    }

    private static func mainViewportPoint(
        from localPoint: Point,
        inSession sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Point {
        var point = localPoint
        var cursor = sessionID
        while let info = page.oopifTargets[cursor], let rootFID = info.rootFrameID {
            if let owner = try await page.sendAllowingRemoteFailure(
                "DOM.getFrameOwner",
                params: ["frameId": .string(rootFID)],
                sessionID: info.parentSessionID
            ),
                let ownerBackendID = owner["backendNodeId"]?.intValue,
                let box = try await page.sendAllowingRemoteFailure(
                    "DOM.getBoxModel",
                    params: ["backendNodeId": .number(Double(ownerBackendID))],
                    sessionID: info.parentSessionID
                ),
                let content = box["model"]?["content"]?.arrayValue,
                content.count >= 2,
                let ox = numericDouble(content[0]),
                let oy = numericDouble(content[1])
            {
                point.x += ox
                point.y += oy
            }
            cursor = info.parentSessionID
        }
        return point
    }

    // MARK: - Input dispatch

    private static func dispatchMouseClick(
        point: Point,
        button: MouseButton,
        count: Int,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        _ = try await page.send(
            "Input.dispatchMouseEvent",
            params: [
                "type": "mouseMoved",
                "x": .number(point.x),
                "y": .number(point.y),
            ],
            sessionID: sessionID
        )
        for clickIndex in 1...count {
            for phase in ["mousePressed", "mouseReleased"] {
                _ = try await page.send(
                    "Input.dispatchMouseEvent",
                    params: [
                        "type": .string(phase),
                        "x": .number(point.x),
                        "y": .number(point.y),
                        "button": .string(button.rawValue),
                        "clickCount": .number(Double(clickIndex)),
                    ],
                    sessionID: sessionID
                )
            }
        }
    }

    private static func selectOptionElement(
        _ element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let ok = try await callElementFunction(
            element.objectID,
            """
            function() {
              const select = this.closest('select');
              if (!select) return false;
              this.selected = true;
              select.dispatchEvent(new Event('input', { bubbles: true }));
              select.dispatchEvent(new Event('change', { bubbles: true }));
              return true;
            }
            """,
            sessionID: element.sessionID,
            on: page
        )
        guard ok.boolValue == true else {
            throw ABError(.actionFailed, "option element has no parent select")
        }
    }

    private static func clearAndFill(
        _ element: BrowserPage.ResolvedElement,
        value: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let prep = try await callElementFunction(
            element.objectID,
            """
            function(val) {
              const tag = (this.tagName || '').toUpperCase();
              if (tag === 'SELECT') {
                const options = Array.from(this.options || []);
                const match = options.find(o => o.value === val || (o.textContent || '').trim() === val);
                if (!match) return { kind: 'select-missing' };
                match.selected = true;
                this.dispatchEvent(new Event('input', { bubbles: true }));
                this.dispatchEvent(new Event('change', { bubbles: true }));
                return { kind: 'done' };
              }
              const type = (this.type || '').toLowerCase();
              if (tag === 'INPUT' && ['date', 'color', 'range', 'time', 'month', 'week'].includes(type)) {
                const desc = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
                desc.set.call(this, val);
                this.dispatchEvent(new Event('input', { bubbles: true }));
                this.dispatchEvent(new Event('change', { bubbles: true }));
                return { kind: 'done' };
              }
              return {
                kind: 'text',
                hadText: this.isContentEditable ? (this.textContent || '').length > 0 : (this.value || '').length > 0
              };
            }
            """,
            arguments: [.string(value)],
            sessionID: element.sessionID,
            on: page
        )
        switch prep["kind"]?.stringValue {
        case "done":
            return
        case "select-missing":
            throw ABError(.actionFailed, "no option matching \"\(value)\"")
        default:
            break
        }

        _ = try await page.send(
            "DOM.focus", params: ["backendNodeId": .number(Double(element.backendNodeID))],
            sessionID: element.sessionID)
        _ = try await callElementFunction(
            element.objectID,
            """
            function() {
              if (this.select) {
                this.select();
              } else if (this.setSelectionRange && typeof this.value === 'string') {
                this.setSelectionRange(0, this.value.length);
              } else if (this.isContentEditable) {
                const range = document.createRange();
                range.selectNodeContents(this);
                const sel = window.getSelection();
                sel.removeAllRanges();
                sel.addRange(range);
              }
              return true;
            }
            """,
            sessionID: element.sessionID,
            on: page
        )
        if prep["hadText"]?.boolValue == true {
            try await dispatchKeyPress(
                KeyPress(key: "Backspace", code: "Backspace", windowsVirtualKeyCode: 8, text: nil, modifiers: 0),
                sessionID: element.sessionID,
                on: page
            )
        }
        if !value.isEmpty {
            _ = try await page.send(
                "Input.insertText",
                params: ["text": .string(value)],
                sessionID: element.sessionID
            )
        }
    }

    private static func typeText(
        _ text: String,
        into element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        _ = try await page.send(
            "DOM.focus", params: ["backendNodeId": .number(Double(element.backendNodeID))],
            sessionID: element.sessionID)
        for character in text {
            if character == "\n" || character == "\r" {
                if let enter = try? KeyPress(parsing: "Enter") {
                    try await dispatchKeyPress(enter, sessionID: element.sessionID, on: page)
                }
            } else if character.isASCII, let keyPress = try? KeyPress(parsing: String(character)) {
                try await dispatchKeyPress(keyPress, sessionID: element.sessionID, on: page)
            } else {
                _ = try await page.send(
                    "Input.insertText",
                    params: ["text": .string(String(character))],
                    sessionID: element.sessionID
                )
            }
        }
    }

    private static func dispatchKeyPress(
        _ keyPress: KeyPress,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let downType = keyPress.text != nil ? "keyDown" : "rawKeyDown"
        var downParams: [String: JSONValue] = [
            "type": .string(downType),
            "key": .string(keyPress.key),
            "modifiers": .number(Double(keyPress.modifiers)),
            "windowsVirtualKeyCode": .number(Double(keyPress.windowsVirtualKeyCode)),
            "nativeVirtualKeyCode": .number(Double(keyPress.windowsVirtualKeyCode)),
        ]
        if !keyPress.code.isEmpty {
            downParams["code"] = .string(keyPress.code)
        }
        if let text = keyPress.text {
            downParams["text"] = .string(text)
            downParams["unmodifiedText"] = .string(text)
        }
        _ = try await page.send("Input.dispatchKeyEvent", params: .object(downParams), sessionID: sessionID)

        var upParams = downParams
        upParams["type"] = "keyUp"
        upParams["text"] = nil
        upParams["unmodifiedText"] = nil
        _ = try await page.send("Input.dispatchKeyEvent", params: .object(upParams), sessionID: sessionID)
    }

    // MARK: - Wait & DOM helpers

    private static func isWaitSatisfied(
        _ spec: WaitSpec,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        if spec.loadComplete {
            if page.isMainFrameLoading() { return false }
            let mainSID = page.mainSessionID
            let stateRes = try await page.sendWithDeadline(deadline, what: "wait") { [page, mainSID] in
                try await page.send(
                    "Runtime.evaluate",
                    params: ["expression": "document.readyState", "returnByValue": true],
                    sessionID: mainSID
                )
            }
            if stateRes["result"]?["value"]?.stringValue != "complete" {
                return false
            }
        }

        if let urlSubstring = spec.urlSubstring {
            let summary = try await page.readPageSummary()
            if !summary.url.contains(urlSubstring) {
                return false
            }
        }

        if let expectedText = spec.text {
            let contextID = try await page.isolatedContextID(frameID: page.mainFrameID, sessionID: page.mainSessionID)
            let mainSID = page.mainSessionID
            let res = try await page.sendWithDeadline(deadline, what: "wait") { [page, mainSID] in
                try await page.send(
                    "Runtime.evaluate",
                    params: [
                        "expression": .string("((document.body && document.body.innerText) || '').includes(\(jsString(expectedText)))"),
                        "contextId": .number(Double(contextID)),
                        "returnByValue": true,
                    ],
                    sessionID: mainSID
                )
            }
            if res["result"]?["value"]?.boolValue != true {
                return false
            }
        }

        if let target = spec.target {
            let element: BrowserPage.ResolvedElement?
            do {
                element = try await resolveOnce(target, expectedGeneration: nil, on: page)
            } catch {
                if error.code == .staleRef {
                    element = nil
                } else {
                    throw error
                }
            }
            switch spec.state {
            case .attached:
                if element == nil { return false }
            case .detached:
                if element != nil { return false }
            case .visible:
                guard let element else { return false }
                let visible = try await isElementVisible(element, on: page)
                if !visible { return false }
            case .hidden:
                if let element, try await isElementVisible(element, on: page) {
                    return false
                }
            }
        }

        if let predicateJS = spec.predicateJS {
            let mainSID = page.mainSessionID
            let res = try await page.sendWithDeadline(deadline, what: "wait") { [page, mainSID] in
                try await page.send(
                    "Runtime.evaluate",
                    params: [
                        "expression": .string("Promise.resolve().then(() => (\(predicateJS))).then(Boolean)"),
                        "returnByValue": true,
                        "awaitPromise": true,
                    ],
                    sessionID: mainSID
                )
            }
            if let exception = res["exceptionDetails"] {
                let desc =
                    exception["exception"]?["description"]?.stringValue
                    ?? exception["text"]?.stringValue
                    ?? "predicate threw an exception"
                if exception["exception"]?["className"]?.stringValue == "SyntaxError"
                    || desc.hasPrefix("SyntaxError:")
                {
                    throw ABError(.invalidArguments, "invalid --fn predicate: \(desc)")
                }
                return false
            }
            if res["result"]?["value"]?.boolValue != true {
                return false
            }
        }

        return true
    }

    private static func isElementVisible(
        _ element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        let styleCheck = try await callElementFunction(
            element.objectID,
            "function() { const s = getComputedStyle(this); return s.visibility !== 'hidden' && s.display !== 'none'; }",
            sessionID: element.sessionID,
            on: page
        )
        guard styleCheck.boolValue == true else { return false }
        return try await contentCenter(backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page) != nil
    }

    private static func readDOMSequence(frameID: String, sessionID: String, on page: isolated BrowserPage) async -> Int? {
        guard !frameID.isEmpty, !sessionID.isEmpty,
            let contextID = try? await page.isolatedContextID(frameID: frameID, sessionID: sessionID)
        else { return nil }
        let res = try? await page.send(
            "Runtime.evaluate",
            params: [
                "expression": """
                (() => {
                  if (!globalThis.__abDomObserver) {
                    globalThis.__abDomSeq = 0;
                    const obs = new MutationObserver(() => { globalThis.__abDomSeq += 1; });
                    if (document.documentElement) {
                      obs.observe(document.documentElement, { subtree: true, childList: true, attributes: true, characterData: true });
                    }
                    globalThis.__abDomObserver = obs;
                  }
                  return globalThis.__abDomSeq;
                })()
                """,
                "contextId": .number(Double(contextID)),
                "returnByValue": true,
            ],
            sessionID: sessionID
        )
        return res?["result"]?["value"]?.intValue
    }

    private static func assertValidCSSSelector(
        _ selector: String,
        sessionID: String,
        frameID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let contextID = try await page.isolatedContextID(frameID: frameID, sessionID: sessionID)
        let check = try await page.send(
            "Runtime.evaluate",
            params: [
                "expression": .string("(() => { try { document.querySelector(\(jsString(selector))); return null; } catch (e) { return String(e.message || e); } })()"),
                "contextId": .number(Double(contextID)),
                "returnByValue": true,
            ],
            sessionID: sessionID
        )
        if let message = check["result"]?["value"]?.stringValue, !message.isEmpty {
            throw ABError(.invalidArguments, "invalid css selector: \(message)", details: ["target": .string("css=\(selector)")])
        }
    }

    private static func callElementFunction(
        _ objectID: String,
        _ functionDeclaration: String,
        arguments: [JSONValue] = [],
        objectIDArguments: Bool = false,
        awaitPromise: Bool = false,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> JSONValue {
        let callArgs: [JSONValue] = arguments.map { arg in
            if objectIDArguments, let id = arg.stringValue {
                return ["objectId": .string(id)]
            }
            return ["value": arg]
        }
        var params: [String: JSONValue] = [
            "objectId": .string(objectID),
            "functionDeclaration": .string(functionDeclaration),
            "returnByValue": true,
            "awaitPromise": .bool(awaitPromise),
        ]
        if !callArgs.isEmpty {
            params["arguments"] = .array(callArgs)
        }
        let response = try await page.send("Runtime.callFunctionOn", params: .object(params), sessionID: sessionID)
        if let exception = response["exceptionDetails"] {
            let msg = exception["exception"]?["description"]?.stringValue ?? exception["text"]?.stringValue ?? "script error"
            throw ABError(.actionFailed, msg)
        }
        return BrowserPage.extractEvalValue(from: response["result"])
    }

    private static func staleRefError(_ ref: Ref, generation: Int) -> ABError {
        ABError(
            .staleRef,
            "\(ref) is no longer attached to the document",
            hint: "run `snapshot` and use a ref from its output",
            details: ["ref": .string(ref.description), "generation": .number(Double(generation))]
        )
    }

    private static func jsString(_ text: String) -> String {
        guard let bytes = try? JSONCoding.encode(text) else { return "\"\"" }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func numericDouble(_ value: JSONValue) -> Double? {
        guard case .number(let d) = value else { return nil }
        return d
    }
}
