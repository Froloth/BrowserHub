internal import ABCore
internal import Foundation

/// Executes planned actions against a `BrowserPage` and dispatches the resulting input events.
/// Wait conditions and property reads are delegated to `PageWaiter` and `PageInspector`.
enum ActionExecutor {
    /// Page state captured before the first step, used to classify the action's effect.
    private struct ActionBaseline {
        var deadline: ContinuousClock.Instant
        var generation: Int
        var url: String
        var mainLoaderID: String
        var mainDOMSequence: Int?
    }

    /// State carried between plan steps.
    private struct ExecutionState {
        var targetSpec: TargetResolver.TargetSpec?
        var resolvedElement: BrowserPage.ResolvedElement?
        var clickPoint: TargetResolver.Point?
        var isSelectOptionClick = false
        var targetDOMSeqBefore: Int?
        var shouldScrollIntoView = false

        func element(for step: String) throws(ABError) -> BrowserPage.ResolvedElement {
            guard let resolvedElement else {
                throw ABError(.internalError, "\(step) step missing resolved element")
            }
            return resolvedElement
        }
    }

    // MARK: - Entry points

    static func execute(
        _ steps: [ActionStep],
        includeSnapshot: Bool,
        timeout: Duration,
        on page: isolated BrowserPage
    ) async throws(ABError) -> ActionOutcome {
        let baseline = await captureBaseline(timeout: timeout, on: page)
        var state = ExecutionState()
        for step in steps {
            try await perform(step, state: &state, baseline: baseline, on: page)
        }
        return try await finishAction(baseline: baseline, state: state, includeSnapshot: includeSnapshot, on: page)
    }

    static func wait(_ spec: WaitSpec, timeout: Duration, on page: isolated BrowserPage)
        async throws(ABError) -> WaitOutcome {
        try await PageWaiter.wait(spec, timeout: timeout, on: page)
    }

    static func getProperty(
        _ property: PageProperty,
        target: ActionTarget?,
        attribute: String?,
        expectedGeneration: Int?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> PropertyOutcome {
        try await PageInspector.getProperty(
            property, target: target, attribute: attribute, expectedGeneration: expectedGeneration, on: page)
    }

    // MARK: - Step execution

    private static func captureBaseline(timeout: Duration, on page: isolated BrowserPage) async -> ActionBaseline {
        ActionBaseline(
            deadline: page.clock.now + timeout,
            generation: page.refs.generation,
            url: page.currentURL,
            mainLoaderID: page.mainLoaderID,
            mainDOMSequence: await PageInspector.readDOMSequence(
                frameID: page.mainFrameID, sessionID: page.mainSessionID, on: page)
        )
    }

    private static func perform(
        _ step: ActionStep,
        state: inout ExecutionState,
        baseline: ActionBaseline,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        switch step {
        case let .resolve(target, expectedGeneration):
            state.targetSpec = TargetResolver.TargetSpec(target: target, expectedGeneration: expectedGeneration)
        case .scrollIntoView:
            state.shouldScrollIntoView = true
        case .requireActionable(let requirement):
            try await prepareTarget(requirement, state: &state, deadline: baseline.deadline, on: page)
        case let .mouseClick(button, count):
            try await performClick(button: button, count: count, state: state, on: page)
        case .clearAndFill(let value):
            try await clearAndFill(state.element(for: "clearAndFill"), value: value, on: page)
        case .typeText(let text):
            try await typeText(text, into: state.element(for: "typeText"), on: page)
        case .dispatchKey(let keyPress):
            try await dispatchKey(keyPress, focusing: state.resolvedElement, on: page)
        case .settle:
            try await page.waitForActionSettle(preMainLoaderID: baseline.mainLoaderID, deadline: baseline.deadline)
        }
    }

    private static func prepareTarget(
        _ requirement: ActionabilityRequirement,
        state: inout ExecutionState,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        guard let targetSpec = state.targetSpec else {
            throw ABError(.internalError, "action plan missing target before actionability check")
        }
        let prepared = try await TargetResolver.prepareActionableTarget(
            targetSpec,
            requirement: requirement,
            scrollIntoView: state.shouldScrollIntoView,
            deadline: deadline,
            on: page
        )
        state.shouldScrollIntoView = false
        state.resolvedElement = prepared.element
        state.clickPoint = prepared.point
        state.isSelectOptionClick = prepared.isSelectOption
        state.targetDOMSeqBefore = await PageInspector.readDOMSequence(
            frameID: prepared.element.frameID, sessionID: prepared.element.sessionID, on: page)
    }

    private static func performClick(
        button: MouseButton,
        count: Int,
        state: ExecutionState,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let element = try state.element(for: "mouseClick")
        if state.isSelectOptionClick {
            try await selectOptionElement(element, on: page)
            return
        }
        guard let point = state.clickPoint else {
            throw ABError(.actionFailed, "target has no clickable viewport coordinates")
        }
        try await dispatchMouseClick(point: point, button: button, count: count, sessionID: element.sessionID, on: page)
    }

    private static func dispatchKey(
        _ keyPress: KeyPress,
        focusing element: BrowserPage.ResolvedElement?,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        if let element {
            _ = try await page.send(
                "DOM.focus", params: ["backendNodeId": .number(Double(element.backendNodeID))],
                sessionID: element.sessionID)
        }
        let sessionID = element?.sessionID ?? page.mainSessionID
        try await dispatchKeyPress(keyPress, sessionID: sessionID, on: page)
    }

    private static func finishAction(
        baseline: ActionBaseline,
        state: ExecutionState,
        includeSnapshot: Bool,
        on page: isolated BrowserPage
    ) async throws(ABError) -> ActionOutcome {
        await page.waitForPendingOOPIFs(until: baseline.deadline)
        let summary = await page.readPageSummary()
        let navigated = page.refs.generation != baseline.generation || summary.url != baseline.url
        let postMainDOMSeq = await PageInspector.readDOMSequence(
            frameID: page.mainFrameID, sessionID: page.mainSessionID, on: page)
        let targetMutated = await targetFrameMutated(state, on: page)
        let mainMutated = baseline.mainDOMSequence != nil && postMainDOMSeq != baseline.mainDOMSequence
        let domChanged = navigated || targetMutated || mainMutated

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

    /// Reports whether the target's own (non-main) frame mutated since the target was prepared.
    private static func targetFrameMutated(_ state: ExecutionState, on page: isolated BrowserPage) async -> Bool {
        guard let element = state.resolvedElement, element.frameID != page.mainFrameID,
            let before = state.targetDOMSeqBefore,
            let after = await PageInspector.readDOMSequence(
                frameID: element.frameID, sessionID: element.sessionID, on: page)
        else {
            return false
        }
        return after != before
    }

}

// MARK: - Input dispatch

extension ActionExecutor {
    private static let selectOptionScript = """
        function() {
          const select = this.closest('select');
          if (!select) return false;
          this.selected = true;
          select.dispatchEvent(new Event('input', { bubbles: true }));
          select.dispatchEvent(new Event('change', { bubbles: true }));
          return true;
        }
        """

    private static let fillPreparationScript = """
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
        """

    private static let selectAllContentsScript = """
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
        """

    private static func dispatchMouseClick(
        point: TargetResolver.Point,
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
                "y": .number(point.y)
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
                        "clickCount": .number(Double(clickIndex))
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
        let ok = try await PageInspector.callElementFunction(
            element.objectID, selectOptionScript, sessionID: element.sessionID, on: page)
        guard ok.boolValue == true else {
            throw ABError(.actionFailed, "option element has no parent select")
        }
    }

    private static func clearAndFill(
        _ element: BrowserPage.ResolvedElement,
        value: String,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let prep = try await PageInspector.callElementFunction(
            element.objectID,
            fillPreparationScript,
            arguments: [.string(value)],
            sessionID: element.sessionID,
            on: page
        )
        switch prep["kind"]?.stringValue {
        case "done":
            return
        case "select-missing":
            throw ABError(.actionFailed, "no option matches the fill value", hint: "fill with an option value or label")
        default:
            break
        }

        _ = try await page.send(
            "DOM.focus", params: ["backendNodeId": .number(Double(element.backendNodeID))],
            sessionID: element.sessionID)
        _ = try await PageInspector.callElementFunction(
            element.objectID, selectAllContentsScript, sessionID: element.sessionID, on: page)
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
            "nativeVirtualKeyCode": .number(Double(keyPress.windowsVirtualKeyCode))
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
}
