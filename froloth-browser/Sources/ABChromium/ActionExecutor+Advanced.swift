internal import ABCore

/// Hover, select and wheel steps, and the pointer primitives the drag and the pixel view share.
extension ActionExecutor {
    /// One turn of the wheel at a point of a frame's viewport.
    struct WheelTurn {
        var point: TargetResolver.Point
        var deltaX: Double
        var deltaY: Double
        var sessionID: String
    }

    /// Resolves once no scroll event arrived for 80 ms, or after half a second.
    private static let scrollIdleScript = """
        new Promise((resolve) => {
          const started = performance.now();
          let last = started;
          const mark = () => { last = performance.now(); };
          addEventListener('scroll', mark, { capture: true, passive: true });
          const tick = () => {
            const now = performance.now();
            if (now - last >= 80 || now - started >= 500) {
              removeEventListener('scroll', mark, { capture: true });
              resolve(true);
            } else {
              setTimeout(tick, 16);
            }
          };
          setTimeout(tick, 16);
        })
        """

    // MARK: - Steps

    static func performAdvanced(
        _ step: ActionStep,
        state: inout ExecutionState,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        switch step {
        case .mouseMove:
            let element = try state.element(for: "mouseMove")
            guard let point = state.clickPoint else {
                throw ABError(.actionFailed, "target has no viewport coordinates to hover over")
            }
            try await movePointer(to: point, sessionID: element.sessionID, on: page)
        case .selectOptions(let values):
            try await chooseOptions(.values(values), in: state.element(for: "selectOptions"), on: page)
        case let .resolveDestination(target, expectedGeneration):
            state.destinationSpec = TargetResolver.TargetSpec(target: target, expectedGeneration: expectedGeneration)
        case .requireDestinationActionable:
            try await prepareDestination(state: &state, deadline: deadline, on: page)
        case .mouseDrag:
            try await performDrag(state, deadline: deadline, on: page)
        case let .mouseWheel(point, deltaX, deltaY):
            let turn = try await wheelTurn(at: point, deltaX: deltaX, deltaY: deltaY, state: state, on: page)
            try await dispatchWheel(turn, frameID: state.resolvedElement?.frameID, deadline: deadline, on: page)
        case .resolve, .scrollIntoView, .requireActionable, .mouseClick, .clearAndFill, .typeText, .dispatchKey,
            .settle:
            // The step is not named: a fill or type step carries what was typed.
            throw ABError(.internalError, "a keyboard or click step reached the pointer step executor")
        }
    }

    // MARK: - Hover

    /// Moves the pointer to a point of a frame's viewport. `buttons` is 1 while the left button is down.
    static func movePointer(
        to point: TargetResolver.Point,
        buttons: Int = 0,
        sessionID: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        var params: [String: JSONValue] = ["type": "mouseMoved", "x": .number(point.x), "y": .number(point.y)]
        if buttons != 0 {
            params["button"] = "left"
            params["buttons"] = .number(Double(buttons))
        }
        _ = try await page.send("Input.dispatchMouseEvent", params: .object(params), sessionID: sessionID)
    }

    // MARK: - Wheel

    /// Where the wheel turns: over the prepared target, at the given point of the main viewport, or at
    /// its centre.
    private static func wheelTurn(
        at point: ViewportPoint?,
        deltaX: Double,
        deltaY: Double,
        state: ExecutionState,
        on page: isolated BrowserPage
    ) async throws(ABError) -> WheelTurn {
        if let element = state.resolvedElement {
            guard let over = state.clickPoint else {
                throw ABError(.actionFailed, "target has no viewport coordinates to scroll over")
            }
            return WheelTurn(point: over, deltaX: deltaX, deltaY: deltaY, sessionID: element.sessionID)
        }
        let place: TargetResolver.Point
        if let point {
            place = TargetResolver.Point(x: point.x, y: point.y)
        } else {
            place = try await viewportCenter(on: page)
        }
        return WheelTurn(point: place, deltaX: deltaX, deltaY: deltaY, sessionID: page.mainSessionID)
    }

    private static func viewportCenter(on page: isolated BrowserPage) async throws(ABError) -> TargetResolver.Point {
        let metrics = try await page.send("Page.getLayoutMetrics", sessionID: page.mainSessionID)
        let viewport = metrics["cssVisualViewport"] ?? metrics["visualViewport"]
        guard case .number(let width)? = viewport?["clientWidth"],
            case .number(let height)? = viewport?["clientHeight"], width > 0, height > 0
        else {
            throw ABError(.engineError, "Page.getLayoutMetrics returned no viewport size")
        }
        return TargetResolver.Point(x: width / 2, y: height / 2)
    }

    /// Turns the wheel and waits until the scroll it caused has come to rest. `frameID` names the frame
    /// of the target; nil is the main frame.
    static func dispatchWheel(
        _ turn: WheelTurn,
        frameID: String? = nil,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let params: JSONValue = [
            "type": "mouseWheel", "x": .number(turn.point.x), "y": .number(turn.point.y),
            "deltaX": .number(turn.deltaX), "deltaY": .number(turn.deltaY)
        ]
        let sessionID = turn.sessionID
        _ = try await page.sendWithDeadline(deadline, what: "wheel input") {
            try await page.send("Input.dispatchMouseEvent", params: params, sessionID: sessionID)
        }
        // The browser animates a wheel scroll; a page that cannot be asked is not waited for.
        let idleDeadline = min(deadline, page.clock.now + .milliseconds(700))
        guard let contextID = try? await page.isolatedContextID(
            frameID: frameID ?? page.mainFrameID, sessionID: sessionID)
        else { return }
        let idle: JSONValue = [
            "expression": .string(scrollIdleScript), "contextId": .number(Double(contextID)), "awaitPromise": true,
            "returnByValue": true
        ]
        _ = try? await page.sendWithDeadline(idleDeadline, what: "scroll to rest") {
            try await page.send("Runtime.evaluate", params: idle, sessionID: sessionID)
        }
    }
}
