import ABCore
import Testing

@Suite struct ActionCoreTests {
    @Test(arguments: [
        "about:blank",
        "http://127.0.0.1:8080/login",
        "https://example.test/a/b?q=1#top",
        "HTTP://LOCALHOST:3000"
    ])
    func acceptsValidPageURLs(raw: String) throws {
        let parsed = try PageURL(parsing: raw)
        #expect(parsed.rawValue == raw)
        #expect(parsed.description == raw)
    }

    @Test(arguments: [
        "",
        " ",
        "example.test",
        "file:///etc/passwd",
        "javascript:alert(1)",
        "data:text/html,hi",
        "http://",
        "https://example.test/a b",
        "https://example.test/\n"
    ])
    func rejectsInvalidPageURLs(raw: String) {
        let error = #expect(throws: ABError.self) { try PageURL(parsing: raw) }
        #expect(error?.code == .invalidArguments)
        #expect(error?.code.exitCode == .usage)
    }

    @Test func parsesActionTargetsAndRejectsFramesOrEmptySelectors() throws {
        #expect(try ActionTarget(parsing: "@e1") == .elementRef(1))
        #expect(try ActionTarget(parsing: "css=button[type=submit]") == .css("button[type=submit]"))
        #expect(ActionTarget.elementRef(4).description == "@e4")
        #expect(ActionTarget.css("#ok").description == "css=#ok")

        let frameErr = #expect(throws: ABError.self) { try ActionTarget(parsing: "@f1") }
        #expect(frameErr?.code == .invalidArguments)
        let emptyCssErr = #expect(throws: ABError.self) { try ActionTarget(parsing: "css=  ") }
        #expect(emptyCssErr?.code == .invalidArguments)
        let bareErr = #expect(throws: ABError.self) { try ActionTarget(parsing: "#login") }
        #expect(bareErr?.code == .invalidArguments)
    }

    @Test func parsesKeyPresses() throws {
        let enter = try KeyPress(parsing: "Enter")
        #expect(enter == KeyPress(key: "Enter", code: "Enter", windowsVirtualKeyCode: 13, text: "\r", modifiers: 0))

        let shiftTab = try KeyPress(parsing: "Shift+Tab")
        #expect(shiftTab == KeyPress(key: "Tab", code: "Tab", windowsVirtualKeyCode: 9, text: nil, modifiers: 8))

        let ctrlA = try KeyPress(parsing: "Control+a")
        #expect(ctrlA == KeyPress(key: "a", code: "KeyA", windowsVirtualKeyCode: 65, text: nil, modifiers: 2))

        let shiftA = try KeyPress(parsing: "Shift+a")
        #expect(shiftA == KeyPress(key: "A", code: "KeyA", windowsVirtualKeyCode: 65, text: "A", modifiers: 8))

        let plus = try KeyPress(parsing: "+")
        #expect(plus == KeyPress(key: "+", code: "Equal", windowsVirtualKeyCode: 187, text: "+", modifiers: 0))

        let shiftPlus = try KeyPress(parsing: "Shift++")
        #expect(shiftPlus == KeyPress(key: "+", code: "Equal", windowsVirtualKeyCode: 187, text: "+", modifiers: 8))

        for bad in ["", "Shift+", "+a", "Control+Control+a", "Bogus+a", "UnknownKey", "\n"] {
            let error = #expect(throws: ABError.self) { try KeyPress(parsing: bad) }
            #expect(error?.code == .invalidArguments)
        }
    }

    @Test func actionPlannerEmitsDeterministicSteps() throws {
        let steps = ActionPlanner.plan(
            .click(
                target: .elementRef(2),
                options: ClickOptions(button: .left, doubleClick: true),
                expectedGeneration: 7
            )
        )
        #expect(
            steps == [
                .resolve(.elementRef(2), expectedGeneration: 7),
                .scrollIntoView,
                .requireActionable(.clickable),
                .mouseClick(button: .left, count: 2),
                .settle
            ]
        )

        let globalPress = ActionPlanner.plan(
            .press(key: try KeyPress(parsing: "Escape"), target: nil, expectedGeneration: nil)
        )
        #expect(globalPress == [.dispatchKey(try KeyPress(parsing: "Escape")), .settle])
    }

    @Test func validatesWaitSpecAndPageProperty() throws {
        #expect(throws: ABError.self) { try WaitSpec().validated() }
        #expect(throws: Never.self) { try WaitSpec(text: "Signed in").validated() }

        #expect(throws: Never.self) { try PageProperty.url.validate(target: nil, attribute: nil) }
        #expect(throws: ABError.self) { try PageProperty.url.validate(target: .elementRef(1), attribute: nil) }
        #expect(throws: ABError.self) { try PageProperty.text.validate(target: nil, attribute: nil) }
        #expect(throws: Never.self) { try PageProperty.attr.validate(target: .css("a"), attribute: "href") }
        #expect(throws: ABError.self) { try PageProperty.attr.validate(target: .css("a"), attribute: "  ") }
        #expect(throws: ABError.self) { try PageProperty.count.validate(target: .elementRef(1), attribute: nil) }
        #expect(throws: Never.self) { try PageProperty.count.validate(target: .css("button"), attribute: nil) }
    }
}
