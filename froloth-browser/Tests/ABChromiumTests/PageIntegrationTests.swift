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
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url("/controls.html")))
            let interactive = try await page.snapshot(mode: .interactive)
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

            _ = try await page.open(try PageURL(parsing: server.url("/shadow.html")))
            let shadowText = SnapshotRenderer.text(try await page.snapshot(mode: .interactive))
            #expect(shadowText.contains(#"- button "Light action" @e"#))
            #expect(shadowText.contains(#"- button "Open shadow action" @e"#))
            #expect(shadowText.contains(#"- button "Closed shadow action" @e"#))
        }
    }

    /// An inline screenshot carries where each `<img>` is, for the reader's image slots; a file does not.
    @Test func anInlineScreenshotCarriesTheRectsOfItsImages() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url("/controls.html")))
            let style = "position:absolute;left:10px;top:30px"
            let pixel = "data:image/gif;base64,R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw=="
            _ = try await page.eval(expression: """
                document.body.innerHTML = '<img alt="Logo" width="40" height="20" style="\(style)" src="\(pixel)">'
                    + '<img alt="Tracker" width="1" height="1" src="\(pixel)">'; 1
                """)
            let shot = try await page.screenshot(
                outputPath: nil, fullPage: false, inline: true, defaultDirectory: NSTemporaryDirectory())
            #expect(shot.base64 != nil && shot.path == nil)
            let images = try #require(shot.images)
            #expect(images.count == 1)
            #expect(images.first?.alt == "Logo" && images.first?.index == 0)
            #expect(images.first?.x == 10 && images.first?.y == 30)
            #expect(images.first?.width == 40 && images.first?.height == 20)
            #expect((images.first?.viewportWidth ?? 0) > 0 && (images.first?.viewportHeight ?? 0) > 0)
            let file = try await page.screenshot(
                outputPath: nil, fullPage: false, inline: false, defaultDirectory: NSTemporaryDirectory())
            #expect(file.images == nil && file.base64 == nil)
            if let path = file.path { try? FileManager.default.removeItem(atPath: path) }
        }
    }

    @Test func clicksInsideCrossSiteIframeViaRef() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await TestBrowser.with { browser in
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url("/frames.html")))
            let before = try await page.snapshot(mode: .interactive)
            let crossButton = findButton(named: "Inner action", insideFrameNamed: "Cross site", in: before.nodes)
            let ref = try #require(crossButton?.ref)

            let clicked = try await page.click(target: .elementRef(refNumber(ref)), includeSnapshot: true)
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
            let page = try await browser.activePage()
            let opened = try await page.open(try PageURL(parsing: server.url("/spa.html")))
            let genBefore = opened.generation
            let snap = try await page.snapshot(mode: .interactive)
            let pushRef = try #require(findNode(role: "button", name: "Push step", in: snap.nodes)?.ref)
            let nextRef = try #require(findNode(role: "link", name: "Next page", in: snap.nodes)?.ref)

            let pushed = try await page.click(target: .elementRef(refNumber(pushRef)))
            #expect(pushed.generation == genBefore)
            #expect(pushed.url.hasSuffix("/spa.html?step=2"))
            let status = try await page.get(property: .text, target: .css("#status"))
            #expect(status.value == "Step 2")

            // Clicking the same ref again still works in the same document generation.
            _ = try await page.click(target: .elementRef(refNumber(pushRef)))

            // Full navigation invalidates old refs and bumps generation.
            let navigated = try await page.click(target: .elementRef(refNumber(nextRef)))
            #expect(navigated.navigated)
            #expect(navigated.generation > genBefore)

            do {
                _ = try await page.click(target: .elementRef(refNumber(pushRef)))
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
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url("/login")))
            try await fillAndSubmitLogin(page)
            try await verifyDashboardEvalAndScreenshot(page, artifacts: tempArtifacts)
            try await verifyHistoryNavigation(page)
            try await verifyTypePressAndWait(page, server: server)
        }
    }

    private func fillAndSubmitLogin(_ page: BrowserPage) async throws {
        let loginSnap = try await page.snapshot(mode: .interactive)
        let emailRef = try #require(findNode(role: "textbox", name: "Email", in: loginSnap.nodes)?.ref)
        let pwRef = try #require(findNode(role: "textbox", name: "Password", in: loginSnap.nodes)?.ref)
        let submitRef = try #require(findNode(role: "button", name: "Continue", in: loginSnap.nodes)?.ref)
        let email = ActionTarget.elementRef(refNumber(emailRef))

        _ = try await page.fill(target: email, value: "first@example.test")
        #expect(try await page.get(property: .value, target: email).value == "first@example.test")
        _ = try await page.fill(target: email, value: "")
        #expect(try await page.get(property: .value, target: email).value == .string(""))
        _ = try await page.fill(target: email, value: "agent@example.test")
        #expect(try await page.get(property: .value, target: email).value == "agent@example.test")
        _ = try await page.fill(target: .elementRef(refNumber(pwRef)), value: "correct-horse-battery-staple")

        do {
            _ = try await page.get(property: .value, target: .elementRef(refNumber(pwRef)))
            Issue.record("password value leaked through get")
        } catch {
            #expect(error.code == .policyBlocked)
        }

        let loggedIn = try await page.click(target: .elementRef(refNumber(submitRef)), includeSnapshot: true)
        #expect(loggedIn.navigated)
        #expect(loggedIn.url.hasSuffix("/dashboard"))
    }

    private func verifyDashboardEvalAndScreenshot(_ page: BrowserPage, artifacts: String) async throws {
        let welcome = try await page.get(property: .text, target: .css("#welcome"))
        #expect(welcome.value == "Welcome, agent@example.test")

        let evalResult = try await page.eval(expression: "document.title")
        #expect(evalResult.value == "Dashboard")

        let shot = try await page.screenshot(
            outputPath: nil, fullPage: true, inline: false, defaultDirectory: artifacts)
        let path = try #require(shot.path)
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        #expect(Array(bytes.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    /// History navigation: back to login, then forward to dashboard, then reload.
    private func verifyHistoryNavigation(_ page: BrowserPage) async throws {
        let back = try await page.back()
        #expect(back.navigated)
        #expect(back.url.hasSuffix("/login"))

        let forward = try await page.forward()
        #expect(forward.navigated)
        #expect(forward.url.hasSuffix("/dashboard"))

        let reloaded = try await page.reload()
        #expect(reloaded.navigated)
        #expect(reloaded.url.hasSuffix("/dashboard"))
    }

    /// Type, press, and wait on controls page.
    private func verifyTypePressAndWait(_ page: BrowserPage, server: FixtureServer) async throws {
        _ = try await page.open(try PageURL(parsing: server.url("/controls.html")))
        let typed = try await page.type(target: .css("#type-box"), text: "hello")
        #expect(typed.domChanged)
        #expect(try await page.get(property: .text, target: .css("#typed-log")).value == "hello")

        _ = try await page.press(key: try KeyPress(parsing: "Shift+a"), target: .css("#key-log"))
        #expect(try await page.get(property: .text, target: .css("#key-log")).value == "A+Shift")

        _ = try await page.click(target: .css("#reveal-btn"))
        let waited = try await page.wait(
            spec: try WaitSpec(target: .css("#delayed-msg"), state: .visible, text: "Loaded async").validated(),
            timeout: .seconds(5))
        #expect(waited.matched)

        do {
            _ = try await page.wait(
                spec: try WaitSpec(target: .css("#never-appears"), state: .visible).validated(),
                timeout: .milliseconds(150))
            Issue.record("wait succeeded unexpectedly")
        } catch {
            #expect(error.code == .timeout)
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

    private func findButton(
        named name: String,
        insideFrameNamed frameName: String,
        in nodes: [SnapshotNode]
    ) -> SnapshotNode? {
        for node in nodes {
            if node.role == AXRole.iframe, node.name == frameName {
                return findNode(role: "button", name: name, in: node.children)
            }
            if let match = findButton(named: name, insideFrameNamed: frameName, in: node.children) { return match }
        }
        return nil
    }
}
