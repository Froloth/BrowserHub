internal import ABCore
internal import Foundation

/// Reads page and element properties and runs JavaScript helpers against resolved elements.
enum PageInspector {
    private static let redactedOuterHTMLScript = """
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
        """

    private static let valueScript =
        "function() { return this.value !== undefined && this.value !== null ? String(this.value) : null; }"

    private static let domSequenceScript = """
        (() => {
          if (!globalThis.__abDomObserver) {
            globalThis.__abDomSeq = 0;
            const obs = new MutationObserver(() => { globalThis.__abDomSeq += 1; });
            if (document.documentElement) {
              obs.observe(
                document.documentElement,
                { subtree: true, childList: true, attributes: true, characterData: true }
              );
            }
            globalThis.__abDomObserver = obs;
          }
          return globalThis.__abDomSeq;
        })()
        """

    // MARK: - Properties

    static func getProperty(
        _ property: PageProperty,
        target: ActionTarget?,
        attribute: String?,
        expectedGeneration: Int?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> PropertyOutcome {
        let summary = await page.readPageSummary()
        let value: JSONValue
        switch property {
        case .url:
            value = .string(summary.url)
        case .title:
            value = .string(summary.title)
        case .count:
            value = try await countMatches(target, on: page)
        case .text, .value, .html, .attr:
            value = try await readElementProperty(
                property, target: target, attribute: attribute, expectedGeneration: expectedGeneration, on: page)
        }
        return PropertyOutcome(
            tab: page.tabID.rawValue,
            url: summary.url,
            generation: page.refs.generation,
            property: property,
            value: value
        )
    }

    private static func countMatches(
        _ target: ActionTarget?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> JSONValue {
        guard case .css(let selector) = target else {
            throw ABError(.invalidArguments, "getting count requires a css= selector")
        }
        try await assertValidCSSSelector(
            selector, sessionID: page.mainSessionID, frameID: page.mainFrameID, on: page)
        let contextID = try await page.isolatedContextID(frameID: page.mainFrameID, sessionID: page.mainSessionID)
        let countRes = try await page.send(
            "Runtime.evaluate",
            params: [
                "expression": .string("document.querySelectorAll(\(jsString(selector))).length"),
                "contextId": .number(Double(contextID)),
                "returnByValue": true
            ],
            sessionID: page.mainSessionID
        )
        let count = countRes["result"]?["value"]?.intValue ?? 0
        return .number(Double(count))
    }

    private static func readElementProperty(
        _ property: PageProperty,
        target: ActionTarget?,
        attribute: String?,
        expectedGeneration: Int?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> JSONValue {
        guard let target else {
            throw ABError(.invalidArguments, "getting \(property.rawValue) requires a target")
        }
        guard let element = try await TargetResolver.resolveOnce(
            target, expectedGeneration: expectedGeneration, on: page)
        else {
            throw ABError(
                .targetNotFound,
                "no element matches \(target)",
                details: ["target": .string(target.description)]
            )
        }
        switch property {
        case .text:
            return try await callElementFunction(
                element.objectID,
                "function() { return this.textContent ?? ''; }",
                sessionID: element.sessionID,
                on: page
            )
        case .html:
            try await assertNotPassword(element, target: target, on: page)
            return try await callElementFunction(
                element.objectID, redactedOuterHTMLScript, sessionID: element.sessionID, on: page)
        case .value:
            try await assertNotPassword(element, target: target, on: page)
            return try await callElementFunction(element.objectID, valueScript, sessionID: element.sessionID, on: page)
        case .attr:
            return try await readAttribute(attribute ?? "", of: element, target: target, on: page)
        case .url, .title, .count:
            return .null
        }
    }

    private static func readAttribute(
        _ attrName: String,
        of element: BrowserPage.ResolvedElement,
        target: ActionTarget,
        on page: isolated BrowserPage
    ) async throws(ABError) -> JSONValue {
        if attrName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "value" {
            try await assertNotPassword(element, target: target, on: page)
        }
        return try await callElementFunction(
            element.objectID,
            "function(name) { return this.getAttribute ? this.getAttribute(name) : null; }",
            arguments: [.string(attrName)],
            sessionID: element.sessionID,
            on: page
        )
    }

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
                throw TargetResolver.staleRefError(.element(number), generation: page.refs.generation)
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

    // MARK: - JavaScript helpers

    static func assertValidCSSSelector(
        _ selector: String,
        sessionID: String,
        frameID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let contextID = try await page.isolatedContextID(frameID: frameID, sessionID: sessionID)
        let expression = "(() => { try { document.querySelector(" + jsString(selector)
            + "); return null; } catch (e) { return String(e.message || e); } })()"
        let check = try await page.send(
            "Runtime.evaluate",
            params: [
                "expression": .string(expression),
                "contextId": .number(Double(contextID)),
                "returnByValue": true
            ],
            sessionID: sessionID
        )
        if let message = check["result"]?["value"]?.stringValue, !message.isEmpty {
            throw ABError(
                .invalidArguments,
                "invalid css selector: \(message)",
                details: ["target": .string("css=\(selector)")]
            )
        }
    }

    /// Reads (installing on first use) the per-document DOM mutation counter used to report `domChanged`.
    static func readDOMSequence(frameID: String, sessionID: String, on page: isolated BrowserPage) async -> Int? {
        guard !frameID.isEmpty, !sessionID.isEmpty,
            let contextID = try? await page.isolatedContextID(frameID: frameID, sessionID: sessionID)
        else { return nil }
        let res = try? await page.send(
            "Runtime.evaluate",
            params: [
                "expression": .string(domSequenceScript),
                "contextId": .number(Double(contextID)),
                "returnByValue": true
            ],
            sessionID: sessionID
        )
        return res?["result"]?["value"]?.intValue
    }

    static func callElementFunction(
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
            "awaitPromise": .bool(awaitPromise)
        ]
        if !callArgs.isEmpty {
            params["arguments"] = .array(callArgs)
        }
        let response = try await page.send("Runtime.callFunctionOn", params: .object(params), sessionID: sessionID)
        if let exception = response["exceptionDetails"] {
            let msg = exception["exception"]?["description"]?.stringValue
                ?? exception["text"]?.stringValue
                ?? "script error"
            throw ABError(.actionFailed, msg)
        }
        return BrowserPage.extractEvalValue(from: response["result"])
    }

    static func jsString(_ text: String) -> String {
        guard let bytes = try? JSONCoding.encode(text), let encoded = String(bytes: bytes, encoding: .utf8) else {
            return "\"\""
        }
        return encoded
    }
}

// MARK: - Layout geometry and OOPIF frame owners

extension PageInspector {
    private struct FrameOwner {
        var parentSessionID: String
        var ownerBackendID: Int
    }

    static func contentCenter(
        backendNodeID: Int,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> TargetResolver.Point? {
        if let quadsResult = try await page.sendAllowingRemoteFailure(
            "DOM.getContentQuads",
            params: ["backendNodeId": .number(Double(backendNodeID))],
            sessionID: sessionID
        ),
            let quads = quadsResult["quads"]?.arrayValue,
            let first = quads.first?.arrayValue,
            first.count == 8 {
            let xs = [first[0], first[2], first[4], first[6]].compactMap(numericDouble)
            let ys = [first[1], first[3], first[5], first[7]].compactMap(numericDouble)
            if xs.count == 4, ys.count == 4 {
                let width = (xs.max() ?? 0) - (xs.min() ?? 0)
                let height = (ys.max() ?? 0) - (ys.min() ?? 0)
                if width > 0 && height > 0 {
                    return TargetResolver.Point(x: xs.reduce(0, +) / 4.0, y: ys.reduce(0, +) / 4.0)
                }
            }
        }
        return nil
    }

    static func nodeAtLocation(
        _ point: TargetResolver.Point,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Int? {
        let hit = try await page.sendAllowingRemoteFailure(
            "DOM.getNodeForLocation",
            params: [
                "x": .number(Double(Int(point.x.rounded()))),
                "y": .number(Double(Int(point.y.rounded()))),
                "includeUserAgentShadowDOM": true
            ],
            sessionID: sessionID
        )
        return hit?["backendNodeId"]?.intValue
    }

    /// Walks from `sessionID` up through OOPIF parents, returning each resolvable frame owner innermost first.
    private static func frameOwners(
        forSession sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> [FrameOwner] {
        var owners: [FrameOwner] = []
        var cursor = sessionID
        while let info = page.oopifTargets[cursor], let rootFID = info.rootFrameID {
            if let owner = try await page.sendAllowingRemoteFailure(
                "DOM.getFrameOwner",
                params: ["frameId": .string(rootFID)],
                sessionID: info.parentSessionID
            ),
                let ownerBackendID = owner["backendNodeId"]?.intValue {
                owners.append(FrameOwner(parentSessionID: info.parentSessionID, ownerBackendID: ownerBackendID))
            }
            cursor = info.parentSessionID
        }
        return owners
    }

    static func scrollAncestorFrames(
        forSession sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        for owner in try await frameOwners(forSession: sessionID, on: page).reversed() {
            _ = try await page.sendAllowingRemoteFailure(
                "DOM.scrollIntoViewIfNeeded",
                params: ["backendNodeId": .number(Double(owner.ownerBackendID))],
                sessionID: owner.parentSessionID
            )
        }
    }

    static func topLevelOwnerBackendID(
        forSession sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Int? {
        try await frameOwners(forSession: sessionID, on: page).last?.ownerBackendID
    }

    static func mainViewportPoint(
        from localPoint: TargetResolver.Point,
        inSession sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) -> TargetResolver.Point {
        var point = localPoint
        for owner in try await frameOwners(forSession: sessionID, on: page) {
            if let box = try await page.sendAllowingRemoteFailure(
                "DOM.getBoxModel",
                params: ["backendNodeId": .number(Double(owner.ownerBackendID))],
                sessionID: owner.parentSessionID
            ),
                let content = box["model"]?["content"]?.arrayValue,
                content.count >= 2,
                let ox = numericDouble(content[0]),
                let oy = numericDouble(content[1]) {
                point.x += ox
                point.y += oy
            }
        }
        return point
    }

    private static func numericDouble(_ value: JSONValue) -> Double? {
        guard case .number(let number) = value else { return nil }
        return number
    }
}
