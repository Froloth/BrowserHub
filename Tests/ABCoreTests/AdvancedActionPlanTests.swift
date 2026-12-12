import ABCore
import Testing

/// The plans of hover, select, drag and scroll, and the checks of a wheel turn.
@Suite struct AdvancedActionPlanTests {
    @Test func hoverMovesThePointerOntoAReachableTarget() {
        #expect(
            ActionPlanner.plan(.hover(target: .css("#menu"), expectedGeneration: 3)) == [
                .resolve(.css("#menu"), expectedGeneration: 3),
                .scrollIntoView,
                .requireActionable(.clickable),
                .mouseMove,
                .settle
            ])
    }

    @Test func selectNeedsAnEditableTargetAndAtLeastOneValue() {
        #expect(
            ActionPlanner.plan(.select(target: .elementRef(4), values: ["r", "Sunny"], expectedGeneration: nil)) == [
                .resolve(.elementRef(4), expectedGeneration: nil),
                .scrollIntoView,
                .requireActionable(.editable),
                .selectOptions(["r", "Sunny"]),
                .settle
            ])
        #expect(throws: Never.self) { try ActionPlanner.validateSelection([""]) }
        let error = #expect(throws: ABError.self) { try ActionPlanner.validateSelection([]) }
        #expect(error?.code == .invalidArguments)
        #expect(error?.message == "select needs at least one value")
    }

    @Test func dragPreparesTheSourceBeforeTheDestination() {
        let steps = ActionPlanner.plan(.drag(source: .elementRef(1), destination: .css("#slot"), expectedGeneration: 9))
        #expect(
            steps == [
                .resolve(.elementRef(1), expectedGeneration: 9),
                .scrollIntoView,
                .requireActionable(.clickable),
                .resolveDestination(.css("#slot"), expectedGeneration: 9),
                .requireDestinationActionable,
                .mouseDrag,
                .settle
            ])
    }

    @Test func scrollTurnsTheWheelOverATargetAPointOrTheViewport() throws {
        let page = try ScrollRequest()
        #expect(page.target == nil && page.point == nil)
        #expect(page.deltaX == 0 && page.deltaY == ScrollRequest.defaultDeltaY)
        #expect(ScrollRequest.defaultDeltaY == 400)
        #expect(
            ActionPlanner.plan(.scroll(page, expectedGeneration: nil)) == [
                .mouseWheel(at: nil, deltaX: 0, deltaY: 400), .settle
            ])

        let point = try ScrollRequest(x: 50, y: 60.5, deltaY: -150)
        #expect(point.point == ViewportPoint(x: 50, y: 60.5))
        #expect(
            ActionPlanner.plan(.scroll(point, expectedGeneration: 2)) == [
                .mouseWheel(at: ViewportPoint(x: 50, y: 60.5), deltaX: 0, deltaY: -150), .settle
            ])

        let target = try ScrollRequest(target: .css("#scroller"), deltaX: 30)
        #expect(
            ActionPlanner.plan(.scroll(target, expectedGeneration: 5)) == [
                .resolve(.css("#scroller"), expectedGeneration: 5),
                .scrollIntoView,
                .requireActionable(.clickable),
                .mouseWheel(at: nil, deltaX: 30, deltaY: 0),
                .settle
            ])
    }

    /// The default distance applies only when neither delta is given: an explicit zero stays zero.
    @Test func theDefaultDistanceFillsInOnlyWhenNoDeltaIsGiven() throws {
        #expect(try ScrollRequest(deltaX: 0).deltaY == 0)
        #expect(try ScrollRequest(deltaY: 0).deltaY == 0)
        #expect(try ScrollRequest(deltaX: 12).deltaX == 12)
        #expect(try ScrollRequest(target: .elementRef(1)).deltaY == 400)
    }

    @Test func scrollRejectsNumbersAndShapesItCannotTurnInto() {
        let invalid: [(String, () throws -> ScrollRequest)] = [
            ("scroll needs a finite x", { try ScrollRequest(x: .infinity, y: 1) }),
            ("scroll needs a finite y", { try ScrollRequest(x: 1, y: .nan) }),
            ("scroll needs a finite deltaX", { try ScrollRequest(deltaX: -.infinity) }),
            ("scroll needs a finite deltaY", { try ScrollRequest(deltaY: .nan) }),
            ("scroll takes a target or a point, not both", { try ScrollRequest(target: .elementRef(1), x: 1, y: 1) }),
            ("scroll takes a target or a point, not both", { try ScrollRequest(target: .css("a"), y: 1) }),
            ("scroll needs both x and y, or neither", { try ScrollRequest(x: 1) }),
            ("scroll needs both x and y, or neither", { try ScrollRequest(y: 1, deltaY: 10) })
        ]
        for (message, make) in invalid {
            let error = #expect(throws: ABError.self, "\(message)") { try make() }
            #expect(error?.code == .invalidArguments)
            #expect(error?.code.exitCode == .usage)
            #expect(error?.message == message)
        }
    }
}
