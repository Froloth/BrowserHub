internal import ABCore
internal import Foundation

/// Polls a page until every condition of a `WaitSpec` holds or the timeout expires.
enum PageWaiter {
    private static let visibleStyleScript = "function() { const s = getComputedStyle(this); "
        + "return s.visibility !== 'hidden' && s.display !== 'none'; }"

    static func wait(
        _ spec: WaitSpec,
        timeout: Duration,
        on page: isolated BrowserPage
    ) async throws(ABError) -> WaitOutcome {
        let deadline = page.clock.now + timeout
        if let target = spec.target, case .css(let selector) = target {
            try await PageInspector.assertValidCSSSelector(
                selector, sessionID: page.mainSessionID, frameID: page.mainFrameID, on: page)
        }

        while true {
            if try await isWaitSatisfied(spec, deadline: deadline, on: page) {
                let summary = await page.readPageSummary()
                return WaitOutcome(
                    tab: page.tabID.rawValue, url: summary.url, generation: page.refs.generation, matched: true)
            }
            guard page.clock.now < deadline else {
                throw ABError(.timeout, "wait condition was not met within \(timeout)", retryable: true)
            }
            try? await page.clock.sleep(for: .milliseconds(50))
        }
    }

    private static func isWaitSatisfied(
        _ spec: WaitSpec,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        if spec.loadComplete, try await !isLoadComplete(deadline: deadline, on: page) {
            return false
        }
        if let urlSubstring = spec.urlSubstring, await !page.readPageSummary().url.contains(urlSubstring) {
            return false
        }
        if let expectedText = spec.text, try await !bodyContainsText(expectedText, deadline: deadline, on: page) {
            return false
        }
        if let target = spec.target, try await !targetMatches(target, state: spec.state, on: page) {
            return false
        }
        if let predicateJS = spec.predicateJS, try await !predicateHolds(predicateJS, deadline: deadline, on: page) {
            return false
        }
        return true
    }

    private static func isLoadComplete(
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        if page.isMainFrameLoading() { return false }
        let mainSID = page.mainSessionID
        let stateRes = try await page.sendWithDeadline(deadline, what: "wait") { [page, mainSID] in
            try await page.send(
                "Runtime.evaluate",
                params: ["expression": "document.readyState", "returnByValue": true],
                sessionID: mainSID
            )
        }
        return stateRes["result"]?["value"]?.stringValue == "complete"
    }

    private static func bodyContainsText(
        _ expectedText: String,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        let contextID = try await page.isolatedContextID(frameID: page.mainFrameID, sessionID: page.mainSessionID)
        let mainSID = page.mainSessionID
        let expression = "((document.body && document.body.innerText) || '').includes("
            + PageInspector.jsString(expectedText) + ")"
        let res = try await page.sendWithDeadline(deadline, what: "wait") { [page, mainSID] in
            try await page.send(
                "Runtime.evaluate",
                params: [
                    "expression": .string(expression),
                    "contextId": .number(Double(contextID)),
                    "returnByValue": true
                ],
                sessionID: mainSID
            )
        }
        return res["result"]?["value"]?.boolValue == true
    }

    private static func targetMatches(
        _ target: ActionTarget,
        state: TargetWaitState,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        let element = try await resolveIgnoringStaleRef(target, on: page)
        switch state {
        case .attached:
            return element != nil
        case .detached:
            return element == nil
        case .visible:
            guard let element else { return false }
            return try await isElementVisible(element, on: page)
        case .hidden:
            guard let element else { return true }
            return try await !isElementVisible(element, on: page)
        }
    }

    private static func resolveIgnoringStaleRef(
        _ target: ActionTarget,
        on page: isolated BrowserPage
    ) async throws(ABError) -> BrowserPage.ResolvedElement? {
        do {
            return try await TargetResolver.resolveOnce(target, expectedGeneration: nil, on: page)
        } catch {
            if error.code == .staleRef {
                return nil
            }
            throw error
        }
    }

    private static func predicateHolds(
        _ predicateJS: String,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        let mainSID = page.mainSessionID
        let res = try await page.sendWithDeadline(deadline, what: "wait") { [page, mainSID] in
            try await page.send(
                "Runtime.evaluate",
                params: [
                    "expression": .string("Promise.resolve().then(() => (\(predicateJS))).then(Boolean)"),
                    "returnByValue": true,
                    "awaitPromise": true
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
                || desc.hasPrefix("SyntaxError:") {
                throw ABError(.invalidArguments, "invalid --fn predicate: \(desc)")
            }
            return false
        }
        return res["result"]?["value"]?.boolValue == true
    }

    private static func isElementVisible(
        _ element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) -> Bool {
        let styleCheck = try await PageInspector.callElementFunction(
            element.objectID,
            visibleStyleScript,
            sessionID: element.sessionID,
            on: page
        )
        guard styleCheck.boolValue == true else { return false }
        return try await PageInspector.contentCenter(
            backendNodeID: element.backendNodeID, sessionID: element.sessionID, on: page) != nil
    }
}
