import ABChromium
import ABCore
import ABFixtureServer
import Foundation
import Testing

@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct PageIntegrationTests {
    @Test func snapshotCoversControlsShadowAndPasswordsWithoutLeakingSecrets() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            _ = try await browser.page.open(try PageURL(parsing: server.url("/controls.html")))
            let interactive = try await browser.page.snapshot(mode: .interactive)
            let text = SnapshotRenderer.text(interactive)
            #expect(!text.contains("topsecret"))
            #expect(text.contains(#"- combobox "Country" "#))
            #expect(text.contains(#"[value="Korea", collapsed]"#))
            #expect(text.contains(#"- option "Korea" "#))
            #expect(text.contains(#"- date "Birthday" "#))
            #expect(text.contains(#"- colorwell "Accent" "#))
            #expect(text.contains(#"- disclosuretriangle "More" "#))
            #expect(text.contains(#"- textbox "Empty secret" @e"#))
            #expect(text.contains(#"[password]"#))
            #expect(text.contains(#"- textbox "Filled secret" @e"#))
            #expect(text.contains(#"[password, filled]"#))

            _ = try await browser.page.open(try PageURL(parsing: server.url("/shadow.html")))
            let shadowText = SnapshotRenderer.text(try await browser.page.snapshot(mode: .interactive))
            #expect(shadowText.contains(#"- button "Light action" @e"#))
            #expect(shadowText.contains(#"- button "Open shadow action" @e"#))
            #expect(shadowText.contains(#"- button "Closed shadow action" @e"#))
        }
    }

    @Test func clicksInsideCrossSiteIframeViaRef() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            _ = try await browser.page.open(try PageURL(parsing: server.url("/frames.html")))
            let before = try await browser.page.snapshot(mode: .interactive)
            let crossButton = findButton(named: "Inner action", insideFrameNamed: "Cross site", in: before.nodes)
            let ref = try #require(crossButton?.ref)

            let clicked = try await browser.page.click(target: .elementRef(refNumber(ref)), includeSnapshot: true)
            #expect(!clicked.navigated)
            #expect(clicked.domChanged)
            let afterText = SnapshotRenderer.text(try #require(clicked.snapshot))
            #expect(afterText.contains(#"- button "Inner clicked" \#(ref)"#))
        }
    }

    @Test func pushStateKeepsRefsWhileDocumentNavigationInvalidatesThem() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            let opened = try await browser.page.open(try PageURL(parsing: server.url("/spa.html")))
            let genBefore = opened.generation
            let snap = try await browser.page.snapshot(mode: .interactive)
            let pushRef = try #require(findNode(role: "button", name: "Push step", in: snap.nodes)?.ref)
            let nextRef = try #require(findNode(role: "link", name: "Next page", in: snap.nodes)?.ref)

            let pushed = try await browser.page.click(target: .elementRef(refNumber(pushRef)))
            #expect(pushed.generation == genBefore)
            #expect(pushed.url.hasSuffix("/spa.html?step=2"))
            let status = try await browser.page.get(property: .text, target: .css("#status"))
            #expect(status.value == "Step 2")

            // Clicking the same ref again still works in the same document generation.
            _ = try await browser.page.click(target: .elementRef(refNumber(pushRef)))

            // Full navigation invalidates old refs and bumps generation.
            let navigated = try await browser.page.click(target: .elementRef(refNumber(nextRef)))
            #expect(navigated.navigated)
            #expect(navigated.generation > genBefore)

            do {
                _ = try await browser.page.click(target: .elementRef(refNumber(pushRef)))
                Issue.record("old ref resolved after document navigation")
            } catch let error as ABError {
                #expect(error.code == .staleRef)
                #expect(error.code.exitCode == .targetNotFound)
            }
        }
    }

    @Test func loginFlowActionsWaitHistoryEvalAndScreenshotWork() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        let tempArtifacts = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-shot-\(UUID().uuidString.prefix(8))").path
        defer { try? FileManager.default.removeItem(atPath: tempArtifacts) }

        try await TestBrowser.with { browser in
            _ = try await browser.page.open(try PageURL(parsing: server.url("/login")))
            let loginSnap = try await browser.page.snapshot(mode: .interactive)
            let emailRef = try #require(findNode(role: "textbox", name: "Email", in: loginSnap.nodes)?.ref)
            let pwRef = try #require(findNode(role: "textbox", name: "Password", in: loginSnap.nodes)?.ref)
            let submitRef = try #require(findNode(role: "button", name: "Continue", in: loginSnap.nodes)?.ref)

            _ = try await browser.page.fill(target: .elementRef(refNumber(emailRef)), value: "first@example.test")
            #expect(try await browser.page.get(property: .value, target: .elementRef(refNumber(emailRef))).value == "first@example.test")
            _ = try await browser.page.fill(target: .elementRef(refNumber(emailRef)), value: "")
            #expect(try await browser.page.get(property: .value, target: .elementRef(refNumber(emailRef))).value == "")
            _ = try await browser.page.fill(target: .elementRef(refNumber(emailRef)), value: "agent@example.test")
            #expect(try await browser.page.get(property: .value, target: .elementRef(refNumber(emailRef))).value == "agent@example.test")
            _ = try await browser.page.fill(target: .elementRef(refNumber(pwRef)), value: "correct-horse-battery-staple")

            do {
                _ = try await browser.page.get(property: .value, target: .elementRef(refNumber(pwRef)))
                Issue.record("password value leaked through get")
            } catch let error as ABError {
                #expect(error.code == .policyBlocked)
            }

            let loggedIn = try await browser.page.click(target: .elementRef(refNumber(submitRef)), includeSnapshot: true)
            #expect(loggedIn.navigated)
            #expect(loggedIn.url.hasSuffix("/dashboard"))

            let welcome = try await browser.page.get(property: .text, target: .css("#welcome"))
            #expect(welcome.value == "Welcome, agent@example.test")

            let evalResult = try await browser.page.eval(expression: "document.title")
            #expect(evalResult.value == "Dashboard")

            let shot = try await browser.page.screenshot(
                outputPath: nil, fullPage: true, inline: false, defaultDirectory: tempArtifacts)
            let path = try #require(shot.path)
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            #expect(Array(bytes.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

            // History navigation: back to login, then forward to dashboard, then reload.
            let back = try await browser.page.back()
            #expect(back.navigated)
            #expect(back.url.hasSuffix("/login"))

            let forward = try await browser.page.forward()
            #expect(forward.navigated)
            #expect(forward.url.hasSuffix("/dashboard"))

            let reloaded = try await browser.page.reload()
            #expect(reloaded.navigated)
            #expect(reloaded.url.hasSuffix("/dashboard"))

            // Type, press, and wait on controls page.
            _ = try await browser.page.open(try PageURL(parsing: server.url("/controls.html")))
            let typed = try await browser.page.type(target: .css("#type-box"), text: "hello")
            #expect(typed.domChanged)
            #expect(try await browser.page.get(property: .text, target: .css("#typed-log")).value == "hello")

            _ = try await browser.page.press(key: try KeyPress(parsing: "Shift+a"), target: .css("#key-log"))
            #expect(try await browser.page.get(property: .text, target: .css("#key-log")).value == "A+Shift")

            _ = try await browser.page.click(target: .css("#reveal-btn"))
            let waited = try await browser.page.wait(
                spec: try WaitSpec(target: .css("#delayed-msg"), state: .visible, text: "Loaded async").validated(),
                timeout: .seconds(5))
            #expect(waited.matched)

            do {
                _ = try await browser.page.wait(
                    spec: try WaitSpec(target: .css("#never-appears"), state: .visible).validated(),
                    timeout: .milliseconds(150))
                Issue.record("wait succeeded unexpectedly")
            } catch let error as ABError {
                #expect(error.code == .timeout)
            }
        }
    }

    private func refNumber(_ ref: Ref) -> Int {
        switch ref {
        case .element(let number), .frame(let number): number
        }
    }

    private func findNode(role: String, name: String, in nodes: [SnapshotNode]) -> SnapshotNode? {
        for node in nodes {
            if node.role == role, node.name == name { return node }
            if let match = findNode(role: role, name: name, in: node.children) { return match }
        }
        return nil
    }

    private func findButton(named name: String, insideFrameNamed frameName: String, in nodes: [SnapshotNode]) -> SnapshotNode? {
        for node in nodes {
            if node.role == AXRole.iframe, node.name == frameName {
                return findNode(role: "button", name: name, in: node.children)
            }
            if let match = findButton(named: name, insideFrameNamed: frameName, in: node.children) { return match }
        }
        return nil
    }
}
