import ABChromium
import ABCore
import Testing

/// The viewport pointer of a person in control, and the selectors a recording keeps for a ref, against
/// a real browser.
@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct PointerInputIntegrationTests {
    @Test func viewportMovesAndClicksCarryTheButtonAndTheCount() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            let menu = try await PointerFixture.center(of: "menu", on: page)
            _ = try await page.viewportMove(x: menu.x, y: menu.y)
            #expect(try await PointerFixture.log(page) == ["hover menu"])
            _ = try await page.viewportClick(x: menu.x, y: menu.y, button: .right)
            #expect(try await PointerFixture.log(page) == ["hover menu", "contextmenu menu"])
            _ = try await page.viewportClick(x: menu.x, y: menu.y, clickCount: 2)
            #expect(try await PointerFixture.log(page) == ["hover menu", "contextmenu menu", "dblclick menu"])
            // The two-argument form is a single left click: no context menu, no double click.
            _ = try await page.viewportClick(x: menu.x, y: menu.y)
            #expect(try await PointerFixture.log(page).count == 3)
        }
    }

    @Test func viewportDragsMoveASliderAndDropADraggableElement() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            let knob = try await PointerFixture.center(of: "knob", on: page)
            let slot = try await PointerFixture.center(of: "slot", on: page)
            _ = try await page.viewportDrag(fromX: knob.x, fromY: knob.y, toX: slot.x, toY: slot.y)
            #expect(try await PointerFixture.log(page) == ["knob 270"])

            let first = try await PointerFixture.center(of: "item-a", on: page)
            let last = try await PointerFixture.center(of: "item-c", on: page)
            _ = try await page.viewportDrag(fromX: first.x, fromY: first.y, toX: last.x, toY: last.y)
            #expect(
                try await PointerFixture.log(page).dropFirst() == [
                    "dragstart item-a", "drop item-a on item-c", "dragend item-a"
                ])
        }
    }

    @Test func insertedTextGoesToWhateverHasTheFocus() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            let field = try await PointerFixture.center(of: "plain", on: page)
            _ = try await page.viewportClick(x: field.x, y: field.y)
            _ = try await page.viewportInsertText("héllo 안녕 ")
            _ = try await page.viewportInsertText("wörld")
            let value = try await PointerFixture.text(page, "document.getElementById('plain').value")
            #expect(value == "héllo 안녕 wörld")
        }
    }

    /// A running pixel view has a frame that shows an action by the time the action returns.
    @Test func anActionWaitsForTheScreencastFrameThatShowsIt() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            _ = try await page.startScreencast(ScreencastOptions(maxWidth: 800, maxHeight: 600))
            // Frames of the page load may still arrive; the action starts from a picture at rest.
            var before = await page.screencastStatus()
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(200))
                let now = await page.screencastStatus()
                if now.sequence == before.sequence { break }
                before = now
            }
            // The hover shows the tip, so the picture changes.
            _ = try await page.hover(target: .css("#menu"))
            let after = await page.screencastStatus()
            #expect(after.active && after.sequence > before.sequence)
            #expect(after.frame?.png != before.frame?.png)
            #expect(await page.stopScreencast().active == false)
        }
    }

    @Test func aRefYieldsSelectorsThatEachNameOnlyItsElement() async throws {
        try await PointerFixture.withPage("/fallbacks.html") { page in
            let nodes = try await page.snapshot(mode: .interactive).nodes
            let save = try #require(PointerFixture.ref(role: "button", name: "Save", in: nodes))
            let saved = await page.semanticFallbacks(for: .elementRef(save))
            #expect(saved.count == 3)
            #expect(saved.prefix(2) == [.css(#"[data-testid="save"]"#), .css("#save-btn")])

            let plain = try #require(PointerFixture.ref(role: "button", name: "Plain action", in: nodes))
            let plainFallbacks = await page.semanticFallbacks(for: .elementRef(plain))
            #expect(!plainFallbacks.isEmpty)
            let link = try #require(PointerFixture.ref(role: "link", name: "Read more", in: nodes))
            let linkFallbacks = await page.semanticFallbacks(for: .elementRef(link))
            #expect(!linkFallbacks.isEmpty)
            for fallback in saved + plainFallbacks + linkFallbacks {
                #expect(try ActionTarget(parsing: fallback.description) == fallback)
                let count = try await page.get(property: .count, target: fallback).value
                #expect(count == 1, "\(fallback.description)")
            }
            // The first selector of the plain button finds it again without the ref.
            _ = try await page.click(target: try #require(plainFallbacks.first))
            #expect(try await PointerFixture.log(page) == ["Plain action"])

            // Two buttons with one name and no attribute cannot be told apart, so nothing is kept.
            let delete = try #require(PointerFixture.ref(role: "button", name: "Delete", in: nodes))
            #expect(await page.semanticFallbacks(for: .elementRef(delete)).isEmpty)
            // Only a ref has fallbacks: a selector is already one, and a stale ref names nothing.
            #expect(await page.semanticFallbacks(for: .css("#save-btn")).isEmpty)
            #expect(await page.semanticFallbacks(for: .elementRef(9999)).isEmpty)
        }
    }

    /// The selectors come from attributes the author wrote. What a field holds is never read.
    @Test func fallbacksOfFieldsNeverCarryTheirValues() async throws {
        try await PointerFixture.withPage("/fallbacks.html") { page in
            let nodes = try await page.snapshot(mode: .interactive).nodes
            let email = try #require(PointerFixture.ref(role: "textbox", name: "you@example.test", in: nodes))
            let secret = try #require(PointerFixture.ref(role: "textbox", name: "Secret", in: nodes))
            let emailFallbacks = await page.semanticFallbacks(for: .elementRef(email))
            let secretFallbacks = await page.semanticFallbacks(for: .elementRef(secret))
            #expect(emailFallbacks == [.css(#"input[name="email"]"#), .css(#"input[placeholder="you@example.test"]"#)])
            #expect(secretFallbacks == [.css(#"input[name="pw"]"#), .css(#"input[aria-label="Secret"]"#)])
            for fallback in emailFallbacks + secretFallbacks {
                #expect(!fallback.description.contains("typed-value-1"))
                #expect(!fallback.description.contains("topsecret"))
            }
            // Typing into the fields changes nothing about the selectors.
            _ = try await page.fill(target: .elementRef(email), value: "someone@else.test")
            #expect(await page.semanticFallbacks(for: .elementRef(email)) == emailFallbacks)
        }
    }
}
