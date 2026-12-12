internal import ABCore

/// Choosing the options of a `<select>` with the keyboard and the mouse, as a person does.
///
/// A drop-down takes the option's label typed while it has focus (the browser's type-ahead); a list box
/// takes a click on each option, with the platform's toggle modifier after the first. The browser fires
/// `input` and `change` itself. Scripts only read the select, and the choice is checked afterwards: when
/// the keyboard cannot reach an option, the step fails instead of setting the value by script.
extension ActionExecutor {
    /// What to choose: options matching values by value, label or text, or the option that is the target.
    enum OptionChoice {
        case values([String])
        case option
    }

    /// Reads the plan for a choice: the option indexes to select, the ones selected now, and how the
    /// select takes input. Called on the select, with `values`, or with `indices` and null `values`.
    private static let selectPlanScript = """
        function(values, indices) {
          if ((this.tagName || '').toUpperCase() !== 'SELECT') return { kind: 'not-select' };
          const wanted = values || indices;
          if (wanted.length > 1 && !this.multiple) return { kind: 'not-multiple' };
          const options = Array.from(this.options || []);
          const trimmed = (text) => (text || '').trim();
          const chosen = [];
          for (let index = 0; index < wanted.length; index += 1) {
            let match;
            if (values) {
              const value = values[index];
              match = options.find((option) => option.value === value)
                || options.find((option) => trimmed(option.label) === value)
                || options.find((option) => trimmed(option.textContent) === value);
            } else {
              match = options[indices[index]];
            }
            if (!match) return { kind: 'missing', index: index };
            const group = match.parentElement;
            const groupDisabled = Boolean(group && group.tagName === 'OPTGROUP' && group.disabled);
            if (match.disabled || groupDisabled) return { kind: 'disabled', index: index };
            if (!chosen.includes(match.index)) chosen.push(match.index);
          }
          // Type-ahead matches what the list shows: the `label` attribute, else the text.
          const label = (option) => (option.label || option.text || '').replace(/\\s+/g, ' ').trim();
          return {
            kind: 'plan',
            listBox: this.multiple || this.size > 1,
            chosen: chosen,
            selected: options.filter((option) => option.selected).map((option) => option.index),
            labels: chosen.map((index) => label(options[index]))
          };
        }
        """

    /// How long Chrome's type-ahead keeps adding keys to one search (one second), with a margin.
    private static let typeAheadWindow = Duration.milliseconds(1100)

    private static let selectedIndexesScript = """
        function() {
          return Array.from(this.options || []).filter((option) => option.selected).map((option) => option.index);
        }
        """

    private static let optionIndexScript = """
        function() { return this.closest('select') ? this.index : -1; }
        """

    /// Chooses options of the select `element` is, or, for `.option`, the option `element` is.
    static func chooseOptions(
        _ choice: OptionChoice,
        in element: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let select: BrowserPage.ResolvedElement
        let valuesArgument: JSONValue
        let indicesArgument: JSONValue
        let count: Int
        switch choice {
        case .values(let values):
            select = element
            valuesArgument = .array(values.map(JSONValue.string))
            indicesArgument = .array([])
            count = values.count
        case .option:
            let reply = try await PageInspector.callElementFunction(
                element.objectID, optionIndexScript, sessionID: element.sessionID, on: page)
            guard let index = reply.intValue, index >= 0,
                let parent = try await relatedElement(
                    of: element, "function() { return this.closest('select'); }", on: page)
            else {
                throw ABError(.actionFailed, "option element has no parent select")
            }
            select = parent
            valuesArgument = .null
            indicesArgument = .array([.number(Double(index))])
            count = 1
        }
        let plan = try await PageInspector.callElementFunction(
            select.objectID, selectPlanScript, arguments: [valuesArgument, indicesArgument],
            sessionID: select.sessionID, on: page)
        let chosen = try checkPlan(plan, count: count)
        let selected = Set(plan["selected"]?.arrayValue?.compactMap(\.intValue) ?? [])
        guard Set(chosen) != selected else { return }

        if plan["listBox"]?.boolValue == true {
            try await clickOptions(chosen, of: select, on: page)
        } else {
            let label = plan["labels"]?.arrayValue?.first?.stringValue ?? ""
            try await typeAhead(label, into: select, on: page)
        }

        let after = try await PageInspector.callElementFunction(
            select.objectID, selectedIndexesScript, sessionID: select.sessionID, on: page)
        guard Set(after.arrayValue?.compactMap(\.intValue) ?? []) == Set(chosen) else {
            throw ABError(
                .actionFailed, "the select did not take the option from keyboard or mouse input",
                hint: "another option's label may start with the same text; "
                    + "click the select and choose with `press`, or snapshot to check its state")
        }
    }

    private static func checkPlan(_ plan: JSONValue, count: Int) throws(ABError) -> [Int] {
        let position = (plan["index"]?.intValue ?? 0) + 1
        switch plan["kind"]?.stringValue {
        case "plan":
            return plan["chosen"]?.arrayValue?.compactMap(\.intValue) ?? []
        case "not-select":
            throw ABError(.actionFailed, "the target is not a select element", hint: "use `fill` for text fields")
        case "not-multiple":
            throw ABError(
                .actionFailed, "the select element takes one option, but \(count) values were given",
                hint: "pass one value, or target a select with the multiple attribute")
        case "missing":
            throw ABError(
                .actionFailed, "no option matches value \(position) of \(count)",
                hint: "select with an option value or label")
        case "disabled":
            throw ABError(.actionFailed, "the option for value \(position) of \(count) is disabled")
        default:
            throw ABError(.engineError, "the select script returned an unexpected result")
        }
    }

    /// Focuses a drop-down and types the option's label; the browser selects the first option whose
    /// label starts with what was typed and fires `input` and `change`.
    private static func typeAhead(
        _ label: String,
        into select: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        guard !label.isEmpty else {
            throw ABError(
                .actionFailed, "the option has no label to type",
                hint: "click the select and choose with `press`")
        }
        // Keys typed within a second of the last ones extend that search instead of starting a new one.
        if let last = page.lastTypeAhead {
            let ready = last + typeAheadWindow
            if page.clock.now < ready {
                try? await page.clock.sleep(until: ready)
            }
        }
        defer { page.lastTypeAhead = page.clock.now }
        _ = try await page.send(
            "DOM.focus", params: ["backendNodeId": .number(Double(select.backendNodeID))],
            sessionID: select.sessionID)
        for character in label {
            let text = String(character)
            let keyPress: KeyPress
            if text == " " {
                keyPress = KeyPress(key: " ", code: "Space", windowsVirtualKeyCode: 32, text: " ", modifiers: 0)
            } else if character.isASCII, let parsed = try? KeyPress(parsing: text), parsed.text == text {
                keyPress = parsed
            } else {
                keyPress = KeyPress(key: text, code: "", windowsVirtualKeyCode: 0, text: text, modifiers: 0)
            }
            try await dispatchKeyPress(keyPress, sessionID: select.sessionID, on: page)
        }
    }

    /// Clicks each option of a list box: the first plainly, which clears the others, and the rest with
    /// the platform's toggle modifier.
    private static func clickOptions(
        _ indexes: [Int],
        of select: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        #if os(macOS)
            let toggle = KeyPress.metaModifier
        #else
            let toggle = KeyPress.controlModifier
        #endif
        for (position, index) in indexes.enumerated() {
            guard let option = try await relatedElement(
                of: select, "function(index) { return this.options[index]; }",
                argument: .number(Double(index)), on: page)
            else {
                throw ABError(.actionFailed, "the option left the select before it was chosen")
            }
            _ = try? await page.send(
                "DOM.scrollIntoViewIfNeeded", params: ["backendNodeId": .number(Double(option.backendNodeID))],
                sessionID: option.sessionID)
            guard let point = try await PageInspector.contentCenter(
                backendNodeID: option.backendNodeID, sessionID: option.sessionID, on: page)
            else {
                throw ABError(.actionFailed, "the option of the list box has no visible layout box")
            }
            let modifiers = position == 0 ? 0 : toggle
            _ = try await page.send(
                "Input.dispatchMouseEvent",
                params: ["type": "mouseMoved", "x": .number(point.x), "y": .number(point.y)],
                sessionID: option.sessionID)
            for phase in ["mousePressed", "mouseReleased"] {
                _ = try await page.send(
                    "Input.dispatchMouseEvent",
                    params: [
                        "type": .string(phase), "x": .number(point.x), "y": .number(point.y), "button": "left",
                        "clickCount": 1, "modifiers": .number(Double(modifiers))
                    ],
                    sessionID: option.sessionID)
            }
        }
    }

    /// The element a read-only function returns for `element`, in the same frame and world.
    private static func relatedElement(
        of element: BrowserPage.ResolvedElement,
        _ functionDeclaration: String,
        argument: JSONValue? = nil,
        on page: isolated BrowserPage
    ) async throws(ABError) -> BrowserPage.ResolvedElement? {
        var params: [String: JSONValue] = [
            "objectId": .string(element.objectID), "functionDeclaration": .string(functionDeclaration),
            "returnByValue": false
        ]
        if let argument {
            params["arguments"] = [["value": argument]]
        }
        guard let response = try await page.sendAllowingRemoteFailure(
            "Runtime.callFunctionOn", params: .object(params), sessionID: element.sessionID),
            let objectID = response["result"]?["objectId"]?.stringValue,
            let described = try await page.sendAllowingRemoteFailure(
                "DOM.describeNode", params: ["objectId": .string(objectID)], sessionID: element.sessionID),
            let backendNodeID = described["node"]?["backendNodeId"]?.intValue
        else {
            return nil
        }
        return BrowserPage.ResolvedElement(
            backendNodeID: backendNodeID, objectID: objectID, sessionID: element.sessionID, frameID: element.frameID)
    }
}
