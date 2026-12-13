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
        let response = try? await evaluateInMainFrame(
            Self.gateEvidenceScript, deadline: deadline, what: "gate detection")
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
            labels: strings("labels"),
            texts: strings("texts"))
    }

    /// Reads the title, the location, frame sources, `data-ab-gate` markers, short heading and control
    /// labels (with the caption of a slider challenge), and short runs of body text: the text directly in
    /// the body and paragraphs. It reads no form value: a paragraph that holds a form control or an
    /// editable region is skipped whole.
    static let gateEvidenceScript = """
        (() => {
          const take = (selector, limit, read) =>
            Array.from(document.querySelectorAll(selector)).slice(0, limit).map(read)
              .filter((text) => typeof text === 'string' && text.length > 0);
          const controls = 'input, textarea, select, [contenteditable]';
          const loose = Array.from(document.body ? document.body.childNodes : [])
            .filter((node) => node.nodeType === Node.TEXT_NODE)
            .map((node) => (node.textContent || '').trim().slice(0, 200))
            .filter((text) => text.length > 0).slice(0, 8);
          return {
            title: document.title,
            url: location.href,
            frames: take('iframe[src]', 32, (frame) => frame.src),
            markers: take('[data-ab-gate]', 4, (node) => node.getAttribute('data-ab-gate') || 'captcha'),
            labels: take(
              'h1, h2, label, button, [role=button], [role=checkbox], [role=slider], [data-nc-lang], .nc-lang-cnt',
              40, (node) => (node.innerText || '').slice(0, 120)),
            texts: loose.concat(take('p', 12,
              (node) => node.querySelector(controls) ? '' : (node.innerText || '').trim().slice(0, 200)))
          };
        })()
        """
}

// MARK: - Pointer input of the pixel view

/// What a person does with the pointer or the keyboard on the picture of the page.
private enum PointerInput: Sendable {
    case click(at: TargetResolver.Point, button: MouseButton, count: Int)
    case wheel(at: TargetResolver.Point, deltaY: Double)
    case move(to: TargetResolver.Point)
    case drag(from: TargetResolver.Point, to: TargetResolver.Point)
    /// One phase of a press the person holds while the pointer moves.
    case held(HeldPointerPhase, at: TargetResolver.Point)
    /// Text for whatever has the focus; it names no point.
    case insertText(String)

    /// True for the press and the moves of a held button: the gesture is not over, so nothing has settled.
    var isMidPress: Bool {
        switch self {
        case .held(.down, _), .held(.move, _): true
        default: false
        }
    }
}

/// The phases of a left-button press that a person holds: the button goes down, the pointer moves with
/// it held, and the button comes up.
private enum HeldPointerPhase: Sendable {
    case down
    case move
    case up
}

extension BrowserPage {
    /// How long a pointer action waits for the screencast to show what it did.
    static let pointerFrameWait: Duration = .milliseconds(400)
    /// How long the press and each move of a held button wait for the picture to follow. Short, so the
    /// page receives the hand's moves close to when the hand made them.
    static let heldPointerFrameWait: Duration = .milliseconds(80)

    /// Presses and releases a button at a viewport point in CSS pixels. The browser decides what is
    /// under the point, as it does for a real pointer.
    public func viewportClick(
        x: Double, y: Double, button: MouseButton = .left, clickCount: Int = 1, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(
            .click(at: TargetResolver.Point(x: x, y: y), button: button, count: clickCount), timeout: timeout)
    }

    /// Turns the wheel at a viewport point. A positive `deltaY` scrolls toward the end of the page.
    public func viewportScroll(
        x: Double, y: Double, deltaY: Double, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(.wheel(at: TargetResolver.Point(x: x, y: y), deltaY: deltaY), timeout: timeout)
    }

    /// Moves the pointer to a viewport point without pressing a button.
    public func viewportMove(
        x: Double, y: Double, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(.move(to: TargetResolver.Point(x: x, y: y)), timeout: timeout)
    }

    /// Presses the left button at a viewport point and keeps it held: the first half of a click, or the
    /// start of a drag the person makes with `viewportPointerMove(pressed: true)`. `viewportPointerUp`
    /// ends it.
    public func viewportPointerDown(
        x: Double, y: Double, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(.held(.down, at: TargetResolver.Point(x: x, y: y)), timeout: timeout)
    }

    /// Moves the pointer to a viewport point. With `pressed` the left button is held, as during a drag:
    /// the page sees each move where and when the person made it, not a line drawn afterwards.
    public func viewportPointerMove(
        x: Double, y: Double, pressed: Bool, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        let point = TargetResolver.Point(x: x, y: y)
        return try await runPointer(pressed ? .held(.move, at: point) : .move(to: point), timeout: timeout)
    }

    /// Releases the left button at a viewport point. At the point of `viewportPointerDown` the page gets
    /// a click; anywhere else it ends a drag.
    public func viewportPointerUp(
        x: Double, y: Double, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(.held(.up, at: TargetResolver.Point(x: x, y: y)), timeout: timeout)
    }

    /// Presses the left button at one viewport point and releases it at another. When the element under
    /// the first point is draggable, the page also gets the HTML5 drag-and-drop events.
    public func viewportDrag(
        fromX: Double, fromY: Double, toX: Double, toY: Double, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        let start = TargetResolver.Point(x: fromX, y: fromY)
        return try await runPointer(.drag(from: start, to: TargetResolver.Point(x: toX, y: toY)), timeout: timeout)
    }

    /// Sends text to whatever has the focus in the page, as a paste or an input method does. The text is
    /// never part of a log line or an error.
    public func viewportInsertText(
        _ text: String, timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runPointer(.insertText(text), timeout: timeout)
    }

    private func runPointer(_ input: PointerInput, timeout: Duration) async throws(ABError) -> ActionOutcome {
        try await ensureAttached()
        let preGeneration = refs.generation
        let preURL = currentURL
        return try await runDialogAware { () async throws(ABError) -> ActionOutcome in
            let deadline = clock.now + timeout
            let preLoaderID = mainLoaderID
            let preFrame = screencast.sequence
            try await dispatch(input, deadline: deadline)
            if input.isMidPress {
                let frameLimit = min(deadline, clock.now + Self.heldPointerFrameWait)
                await waitForScreencastFrame(after: preFrame, until: frameLimit)
                let navigated = refs.generation != preGeneration || currentURL != preURL
                return ActionOutcome(
                    tab: tabID.rawValue, url: currentURL, generation: refs.generation, navigated: navigated,
                    domChanged: navigated, snapshot: nil)
            }
            try await waitForActionSettle(preMainLoaderID: preLoaderID, deadline: deadline)
            let frameWait = if case .insertText = input { Self.actionFrameWait } else { Self.pointerFrameWait }
            await waitForScreencastFrame(after: preFrame, until: min(deadline, clock.now + frameWait))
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
    private func dispatch(_ input: PointerInput, deadline: ContinuousClock.Instant) async throws(ABError) {
        switch input {
        case let .click(point, button, count):
            try await ActionExecutor.dispatchMouseClick(
                point: point, button: button, count: count, sessionID: mainSessionID, on: self)
        case let .wheel(point, deltaY):
            // The frame under the point may belong to another process, so the scroll is not waited for.
            let params: JSONValue = [
                "type": "mouseWheel", "x": .number(point.x), "y": .number(point.y), "deltaX": 0,
                "deltaY": .number(deltaY)
            ]
            _ = try await sendWithDeadline(deadline, what: "wheel input") { [self] in
                try await self.send("Input.dispatchMouseEvent", params: params, sessionID: self.mainSessionID)
            }
        case .move(let point):
            try await ActionExecutor.movePointer(to: point, sessionID: mainSessionID, on: self)
        case let .drag(start, end):
            let gesture = ActionExecutor.DragGesture(from: start, to: end, sessionID: mainSessionID)
            let handles = try await viewportDragHandles(from: start, to: end)
            try await ActionExecutor.drag(gesture, handles: handles, deadline: deadline, on: self)
        case let .held(phase, point):
            try await dispatchHeld(phase, at: point, deadline: deadline)
        case .insertText(let text):
            let sessionID = await focusedFrameSessionID()
            _ = try await sendWithDeadline(deadline, what: "text input") { [self] in
                try await self.send("Input.insertText", params: ["text": .string(text)], sessionID: sessionID)
            }
        }
    }

    /// Sends one phase of a held left button as trusted mouse events. The pointer is put at the point
    /// before the press, as a hand has it there; a move says the button is down; the release says it is up.
    private func dispatchHeld(
        _ phase: HeldPointerPhase, at point: TargetResolver.Point, deadline: ContinuousClock.Instant
    ) async throws(ABError) {
        let place: [String: JSONValue] = ["x": .number(point.x), "y": .number(point.y)]
        let pressed: [String: JSONValue] = ["button": "left", "buttons": 1]
        let events: [[String: JSONValue]] =
            switch phase {
            case .down: [["type": "mouseMoved"], ["type": "mousePressed", "clickCount": 1].merging(pressed) { $1 }]
            case .move: [["type": "mouseMoved"].merging(pressed) { $1 }]
            case .up: [["type": "mouseReleased", "button": "left", "buttons": 0, "clickCount": 1]]
            }
        for event in events {
            let params = JSONValue.object(event.merging(place) { $1 })
            _ = try await sendWithDeadline(deadline, what: "pointer input") { [self] in
                try await self.send("Input.dispatchMouseEvent", params: params, sessionID: self.mainSessionID)
            }
        }
    }

    /// The elements of the main document under the two ends of a drag. Nil when either point is empty.
    private func viewportDragHandles(
        from start: TargetResolver.Point, to end: TargetResolver.Point
    ) async throws(ABError) -> ActionExecutor.DragHandles? {
        let contextID = try await isolatedContextID(frameID: mainFrameID, sessionID: mainSessionID)
        var objectIDs: [String] = []
        for point in [start, end] {
            let found = try await send(
                "Runtime.evaluate",
                params: [
                    "expression": .string("document.elementFromPoint(\(point.x), \(point.y))"),
                    "contextId": .number(Double(contextID)),
                    "returnByValue": false
                ],
                sessionID: mainSessionID)
            guard let objectID = found["result"]?["objectId"]?.stringValue else { return nil }
            objectIDs.append(objectID)
        }
        return ActionExecutor.DragHandles(source: objectIDs[0], destination: objectIDs[1], sessionID: mainSessionID)
    }

    /// The CDP session of the frame that has the focus: the main one, or the session of the out-of-process
    /// frame the focus is in. A frame of the same process shares its parent's session.
    private func focusedFrameSessionID() async -> String {
        var sessionID = mainSessionID
        // A page nests frames a few levels deep at most; the bound keeps a broken page from looping.
        for _ in 0..<8 {
            guard let frameID = rootFrameID(ofSession: sessionID),
                let contextID = try? await isolatedContextID(frameID: frameID, sessionID: sessionID),
                let active = try? await sendAllowingRemoteFailure(
                    "Runtime.evaluate",
                    params: [
                        "expression": "document.activeElement", "returnByValue": false,
                        "contextId": .number(Double(contextID))
                    ],
                    sessionID: sessionID),
                let objectID = active["result"]?["objectId"]?.stringValue,
                let described = try? await sendAllowingRemoteFailure(
                    "DOM.describeNode", params: ["objectId": .string(objectID)], sessionID: sessionID),
                let frameID = described["node"]?["frameId"]?.stringValue,
                let child = frameSessions[frameID], child != sessionID
            else { break }
            sessionID = child
        }
        return sessionID
    }
}
