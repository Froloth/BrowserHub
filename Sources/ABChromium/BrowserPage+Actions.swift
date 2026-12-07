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

    private func runAction(
        _ command: ActionCommand,
        includeSnapshot: Bool,
        timeout: Duration
    ) async throws(ABError) -> ActionOutcome {
        try await ensureAttached()
        let steps = ActionPlanner.plan(command)
        let preGeneration = refs.generation
        let preURL = currentURL
        return try await runDialogAware { () async throws(ABError) -> ActionOutcome in
            try await ActionExecutor.execute(steps, includeSnapshot: includeSnapshot, timeout: timeout, on: self)
        } interrupted: { dialog in
            let navigated = refs.generation != preGeneration || currentURL != preURL
            return ActionOutcome(
                tab: tabID.rawValue, url: currentURL, generation: refs.generation, navigated: navigated,
                domChanged: navigated, snapshot: nil, openedTab: nil, dialog: dialog)
        }
    }
}
