import ABChromium
import ABCore
import Testing

/// Hover, select, drag and scroll against a real browser.
@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct AdvancedActionIntegrationTests {
    private static let scrollY = "window.scrollY"
    private static let scrollerTop = "document.getElementById('scroller').scrollTop"
    private static let color = "document.getElementById('color').value"
    private static let toppings =
        "Array.from(document.getElementById('toppings').selectedOptions).map((o) => o.value).join('+')"

    /// A selection the page cannot take, and the message it is refused with.
    private struct Refusal {
        var target: ActionTarget
        var values: [String]
        var message: String

        init(_ target: ActionTarget, _ values: [String], _ message: String) {
            self.target = target
            self.values = values
            self.message = message
        }
    }

    @Test func hoverMovesThePointerOntoTheTargetWithoutClicking() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            #expect(try await PointerFixture.text(page, "document.getElementById('tip').hidden") == "true")
            let hovered = try await page.hover(target: .css("#menu"))
            #expect(!hovered.navigated)
            #expect(try await PointerFixture.text(page, "document.getElementById('tip').hidden") == "false")
            #expect(try await PointerFixture.log(page) == ["hover menu"])

            let snapshot = try await page.snapshot(mode: .interactive)
            let menu = try #require(PointerFixture.ref(role: "button", name: "Menu", in: snapshot.nodes))
            let again = try await page.hover(target: .elementRef(menu), includeSnapshot: true)
            #expect(again.snapshot != nil)
            // The pointer was already there, so the page saw no second `mouseenter`, and never a click.
            #expect(try await PointerFixture.log(page) == ["hover menu"])
        }
    }

    /// A viewport point is not a document point once the page has scrolled, the centre of an empty
    /// field is its inner editor, and the centre of a box can be one of its children.
    @Test func scrolledPagesFieldsAndContainersStillHitTest() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            _ = try await page.eval(expression: "window.scrollTo(0, 40); 1")
            _ = try await page.click(target: .css("#plain"), timeout: .seconds(5))
            #expect(try await PointerFixture.text(page, "document.activeElement.id") == "plain")
            #expect(try await PointerFixture.text(page, Self.scrollY) == "40")

            let snapshot = try await page.snapshot(mode: .interactive)
            let plain = try #require(PointerFixture.ref(role: "textbox", name: "Plain", in: snapshot.nodes))
            _ = try await page.hover(target: .elementRef(plain), timeout: .seconds(5))

            _ = try await page.eval(expression: "window.scrollTo(0, 250); 1")
            _ = try await page.hover(target: .css("#scroller"), timeout: .seconds(5))
            _ = try await page.eval(expression: "window.scrollTo(0, 0); 1")
            _ = try await page.hover(target: .css("#scroller"), timeout: .seconds(5))
        }
    }

    @Test func selectChoosesOptionsByValueLabelOrText() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            _ = try await page.select(target: .css("#color"), values: ["g"])
            #expect(try await PointerFixture.text(page, Self.color) == "g")
            #expect(try await PointerFixture.log(page) == ["input color g", "change color g"])
            // The `label` attribute, then the text of an option.
            _ = try await page.select(target: .css("#color"), values: ["Sunny"])
            #expect(try await PointerFixture.text(page, Self.color) == "y")
            _ = try await page.select(target: .css("#color"), values: ["Red"])
            #expect(try await PointerFixture.text(page, Self.color) == "r")

            _ = try await page.select(target: .css("#toppings"), values: ["ham", "Pea"])
            #expect(try await PointerFixture.text(page, Self.toppings) == "ham+pea")
            #expect(
                try await PointerFixture.log(page).suffix(2) == ["input toppings ham+pea", "change toppings ham+pea"])
            // A selection replaces the one before it.
            _ = try await page.select(target: .css("#toppings"), values: ["egg"])
            #expect(try await PointerFixture.text(page, Self.toppings) == "egg")

            let snapshot = try await page.snapshot(mode: .interactive)
            let ref = try #require(PointerFixture.ref(role: "combobox", name: "Color", in: snapshot.nodes))
            let selected = try await page.select(target: .elementRef(ref), values: ["g"], includeSnapshot: true)
            #expect(try await PointerFixture.text(page, Self.color) == "g")
            #expect(SnapshotRenderer.text(try #require(selected.snapshot)).contains(#"[value="Green""#))
        }
    }

    @Test func selectRefusesWhatTheElementCannotTakeAndChangesNothing() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            let refused = [
                Refusal(.css("#color"), ["b"], "the option for value 1 of 1 is disabled"),
                Refusal(.css("#color"), ["no-such-option"], "no option matches value 1 of 1"),
                Refusal(.css("#color"), ["r", "g"], "the select element takes one option, but 2 values were given"),
                Refusal(.css("#toppings"), ["ham", "no-such-option"], "no option matches value 2 of 2"),
                Refusal(.css("#plain"), ["r"], "the target is not a select element")
            ]
            for refusal in refused {
                do {
                    _ = try await page.select(target: refusal.target, values: refusal.values, timeout: .seconds(3))
                    Issue.record("the selection succeeded: \(refusal.message)")
                } catch let error as ABError {
                    #expect(error.code == .actionFailed, "\(refusal.message)")
                    #expect(error.message == refusal.message)
                    #expect(!error.message.contains("no-such-option"))
                }
            }
            do {
                _ = try await page.select(target: .css("#color"), values: [])
                Issue.record("a selection without values succeeded")
            } catch let error as ABError {
                #expect(error.code == .invalidArguments)
            }
            #expect(try await PointerFixture.text(page, Self.color) == "r")
            #expect(try await PointerFixture.text(page, Self.toppings).isEmpty)
            #expect(try await PointerFixture.log(page).isEmpty)
        }
    }

    @Test func dragMovesAPointerSliderAndDropsADraggableElement() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            // The knob listens to mouse events only: it follows the pointer while the button is down.
            _ = try await page.drag(source: .css("#knob"), destination: .css("#slot"))
            #expect(try await PointerFixture.log(page) == ["knob 270"])

            // A draggable element also gets the HTML5 events, each exactly once and in order.
            let dropped = try await page.drag(source: .css("#item-a"), destination: .css("#item-c"))
            #expect(!dropped.navigated && dropped.domChanged)
            #expect(
                try await PointerFixture.log(page).dropFirst() == [
                    "dragstart item-a", "drop item-a on item-c", "dragend item-a"
                ])
            let order = "Array.from(document.getElementById('list').children).map((li) => li.id).join()"
            #expect(try await PointerFixture.text(page, order) == "item-b,item-c,item-a")
        }
    }

    @Test func scrollTurnsTheWheelOverThePageATargetOrAPoint() async throws {
        try await PointerFixture.withPage("/pointer.html") { page in
            _ = try await page.scroll(try ScrollRequest())
            #expect(try await PointerFixture.text(page, Self.scrollY) == "400")
            _ = try await page.scroll(try ScrollRequest(deltaY: -150))
            #expect(try await PointerFixture.text(page, Self.scrollY) == "250")
            // A horizontal turn carries no default vertical distance.
            _ = try await page.scroll(try ScrollRequest(deltaX: 50))
            #expect(try await PointerFixture.text(page, Self.scrollY) == "250")

            // Over a target the wheel scrolls the box under it, not the page around it.
            _ = try await page.scroll(try ScrollRequest(target: .css("#scroller"), deltaY: 300))
            #expect(try await PointerFixture.text(page, Self.scrollerTop) == "300")

            let reset = "window.scrollTo(0, 0); document.getElementById('scroller').scrollTop = 0"
            _ = try await page.eval(expression: reset)
            let box = try await PointerFixture.center(of: "scroller", on: page)
            _ = try await page.scroll(try ScrollRequest(x: box.x, y: box.y, deltaY: 120))
            #expect(try await PointerFixture.text(page, Self.scrollerTop) == "120")
            #expect(try await PointerFixture.text(page, Self.scrollY) == "0")
            // A click after a scroll lands on the element, not where it was before the page moved.
            _ = try await page.scroll(try ScrollRequest(x: 600, y: 300, deltaY: 30))
            #expect(try await PointerFixture.text(page, Self.scrollY) == "30")
            _ = try await page.click(target: .css("#knob"), timeout: .seconds(5))
            #expect(try await PointerFixture.log(page) == ["knob 0"])
            #expect(try await PointerFixture.text(page, Self.scrollY) == "30")
        }
    }
}
