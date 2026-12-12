internal import ABCore

// MARK: - Keyboard input

extension ActionExecutor {
    static func typeText(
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

    static func dispatchKeyPress(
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
