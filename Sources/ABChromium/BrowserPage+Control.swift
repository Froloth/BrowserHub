public import ABCore

/// What the control lease needs from a tab: forgetting refs at handback and looking for a gate.
extension BrowserPage {
    /// Forgets every ref and starts a new generation, so a ref handed out before a person took over
    /// fails with `stale_ref` instead of naming whatever is on the page now.
    public func clearRefs() {
        refs.mainFrameNavigated()
        diffBaselines.removeAll()
    }

    /// Looks for a CAPTCHA, anti-bot or sign-in gate on the page. Nil when there is none, or when the
    /// page cannot be read right now (not attached, or blocked by a JavaScript dialog).
    ///
    /// Detection only reads the page. It never interacts with a gate.
    public func detectGate(timeout: Duration = .seconds(2)) async -> GateInfo? {
        guard let evidence = await gateEvidence(timeout: timeout) else { return nil }
        return GateDetector.classify(evidence, tab: tabID)
    }

    /// What the page shows of a gate, read with one script that changes nothing. Nil when the page
    /// cannot be read now: it is not attached, a dialog is open, or it did not answer in time.
    public func gateEvidence(timeout: Duration = .seconds(2)) async -> GateEvidence? {
        guard attached, openDialog == nil else { return nil }
        let deadline = clock.now + timeout
        let response = try? await sendWithDeadline(deadline, what: "gate detection") { [self] in
            try await self.send(
                "Runtime.evaluate",
                params: ["expression": .string(Self.gateEvidenceScript), "returnByValue": true],
                sessionID: self.mainSessionID
            )
        }
        guard let value = response?["result"]?["value"], value["url"]?.stringValue != nil else { return nil }
        return Self.gateEvidence(from: value)
    }

    static func gateEvidence(from value: JSONValue) -> GateEvidence {
        func strings(_ key: String) -> [String] {
            (value[key]?.arrayValue ?? []).compactMap(\.stringValue)
        }
        return GateEvidence(
            title: value["title"]?.stringValue ?? "",
            url: value["url"]?.stringValue ?? "",
            frameURLs: strings("frames"),
            markers: strings("markers"),
            labels: strings("labels"))
    }

    /// Reads the title, the location, frame sources, `data-ab-gate` markers and short heading and
    /// control labels. It reads no form value.
    static let gateEvidenceScript = """
        (() => {
          const take = (selector, limit, read) =>
            Array.from(document.querySelectorAll(selector)).slice(0, limit).map(read)
              .filter((text) => typeof text === 'string' && text.length > 0);
          return {
            title: document.title,
            url: location.href,
            frames: take('iframe[src]', 32, (frame) => frame.src),
            markers: take('[data-ab-gate]', 4, (node) => node.getAttribute('data-ab-gate') || 'captcha'),
            labels: take('h1, h2, label, button, [role=button], [role=checkbox]', 40,
              (node) => (node.innerText || '').slice(0, 120))
          };
        })()
        """
}

// MARK: - Pointer input of the pixel view

/// What a person does with the pointer on the picture of the page.
private enum PointerInput: Sendable {
    case click
    case wheel(deltaY: Double)
}

extension BrowserPage {
    /// How long a pointer action waits for the screencast to show what it did.
    static let pointerFrameWait: Duration = .milliseconds(400)

    /// Presses and releases the left button at a viewport point in CSS pixels. The browser decides what
    /// is under the point, as it does for a real pointer.
    public func viewportClick(
        x: Double, y: Double, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(.click, at: TargetResolver.Point(x: x, y: y), timeout: timeout)
    }

    /// Turns the wheel at a viewport point. A positive `deltaY` scrolls toward the end of the page.
    public func viewportScroll(
        x: Double, y: Double, deltaY: Double, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(.wheel(deltaY: deltaY), at: TargetResolver.Point(x: x, y: y), timeout: timeout)
    }

    private func runPointer(
        _ input: PointerInput, at point: TargetResolver.Point, timeout: Duration
    ) async throws(ABError) -> ActionOutcome {
        try await ensureAttached()
        let preGeneration = refs.generation
        let preURL = currentURL
        return try await runDialogAware { () async throws(ABError) -> ActionOutcome in
            let deadline = clock.now + timeout
            let preLoaderID = mainLoaderID
            let preFrame = screencast.sequence
            try await dispatch(input, at: point, deadline: deadline)
            try await waitForActionSettle(preMainLoaderID: preLoaderID, deadline: deadline)
            await waitForScreencastFrame(after: preFrame, until: min(deadline, clock.now + Self.pointerFrameWait))
            await waitForPendingOOPIFs(until: deadline)
            let summary = await readPageSummary()
            let navigated = refs.generation != preGeneration || summary.url != preURL
            return ActionOutcome(
                tab: tabID.rawValue, url: summary.url, generation: refs.generation, navigated: navigated,
                domChanged: navigated, snapshot: nil)
        } interrupted: { dialog in
            let navigated = refs.generation != preGeneration || currentURL != preURL
            return ActionOutcome(
                tab: tabID.rawValue, url: currentURL, generation: refs.generation, navigated: navigated,
                domChanged: navigated, snapshot: nil, openedTab: nil, dialog: dialog)
        }
    }

    /// Sends the input to the main frame; the browser routes it to the frame under the point.
    private func dispatch(
        _ input: PointerInput, at point: TargetResolver.Point, deadline: ContinuousClock.Instant
    ) async throws(ABError) {
        switch input {
        case .click:
            try await ActionExecutor.dispatchMouseClick(
                point: point, button: .left, count: 1, sessionID: mainSessionID, on: self)
        case .wheel(let deltaY):
            let params: JSONValue = [
                "type": "mouseWheel", "x": .number(point.x), "y": .number(point.y), "deltaX": 0,
                "deltaY": .number(deltaY)
            ]
            _ = try await sendWithDeadline(deadline, what: "wheel input") { [self] in
                try await self.send("Input.dispatchMouseEvent", params: params, sessionID: self.mainSessionID)
            }
        }
    }
}
