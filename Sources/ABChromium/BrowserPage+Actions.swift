public import ABCore

/// Element actions. A JavaScript dialog that opens during an action ends it early; the outcome reports it.
extension BrowserPage {
    public func click(
        target: ActionTarget,
        button: MouseButton = .left,
        doubleClick: Bool = false,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .click(
                target: target,
                options: ClickOptions(button: button, doubleClick: doubleClick),
                expectedGeneration: expectedGeneration
            ),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    public func fill(
        target: ActionTarget,
        value: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .fill(target: target, value: value, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    public func type(
        target: ActionTarget,
        text: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .type(target: target, text: text, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    public func press(
        key: KeyPress,
        target: ActionTarget? = nil,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .press(key: key, target: target, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    /// Moves the pointer over an element, as a person does before a menu or a tooltip opens.
    public func hover(
        target: ActionTarget,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .hover(target: target, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    /// Selects options of a `<select>` by value or label. More than one value needs a multiple select.
    public func select(
        target: ActionTarget,
        values: [String],
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try ActionPlanner.validateSelection(values)
        return try await runAction(
            .select(target: target, values: values, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    /// Presses on `source`, moves to `destination` and releases there. A `draggable` source also gets
    /// the HTML5 drag-and-drop events.
    public func drag(
        source: ActionTarget,
        destination: ActionTarget,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .drag(source: source, destination: destination, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    /// Turns the wheel over the request's target, at its point, or at the centre of the viewport.
    public func scroll(
        _ request: ScrollRequest,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool = false,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> ActionOutcome {
        try await runAction(
            .scroll(request, expectedGeneration: expectedGeneration),
            includeSnapshot: includeSnapshot,
            timeout: timeout
        )
    }

    /// How long an action waits for the screencast to show what it did.
    static let actionFrameWait: Duration = .milliseconds(150)

    private func runAction(
        _ command: ActionCommand,
        includeSnapshot: Bool,
        timeout: Duration
    ) async throws(ABError) -> ActionOutcome {
        try await ensureAttached()
        let steps = ActionPlanner.plan(command)
        let preGeneration = refs.generation
        let preURL = currentURL
        let preFrame = screencast.sequence
        let deadline = clock.now + timeout
        return try await runDialogAware { () async throws(ABError) -> ActionOutcome in
            let outcome = try await ActionExecutor.execute(
                steps, includeSnapshot: includeSnapshot, timeout: timeout, on: self)
            // The steps end with the settle; a running pixel view then gets a frame that shows the action.
            if screencast.active {
                await waitForScreencastFrame(after: preFrame, until: min(deadline, clock.now + Self.actionFrameWait))
            }
            return outcome
        } interrupted: { dialog in
            let navigated = refs.generation != preGeneration || currentURL != preURL
            return ActionOutcome(
                tab: tabID.rawValue, url: currentURL, generation: refs.generation, navigated: navigated,
                domChanged: navigated, snapshot: nil, openedTab: nil, dialog: dialog)
        }
    }
}
