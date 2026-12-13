import ABCore
import ABProtocol
import ABTUI
import TerminalUI
import Testing

/// The left button on the pixel view, sent to the page as the hand works it: a press, the moves while it
/// is held, and a release. Nothing is clicked at the press and no line is drawn after the release.
@Suite struct PixelLiveDragTests {
    /// The picture of the fixture frame: 80 by 30 cells for a viewport of 800 by 600 CSS pixels.
    private static let rect = TerminalRect(x: 2, y: 3, width: 80, height: 30)

    private static func cell(_ column: Int, _ row: Int) -> TerminalPoint {
        TerminalPoint(x: rect.minX + column, y: rect.minY + row)
    }

    /// The viewport point under the middle of a cell of the picture: ten by twenty CSS pixels per cell.
    private static func point(_ column: Int, _ row: Int) -> ABTUI.ViewportPoint {
        ABTUI.ViewportPoint(x: Double(column) * 10 + 5, y: Double(row) * 20 + 10)
    }

    private static func down(_ location: TerminalPoint) -> MouseEvent {
        MouseEvent(kind: .down, button: .left, location: location)
    }

    private static func drag(_ location: TerminalPoint, _ button: TerminalUI.MouseButton? = .left) -> MouseEvent {
        MouseEvent(kind: .drag, button: button, location: location)
    }

    private static func up(_ location: TerminalPoint, _ button: TerminalUI.MouseButton? = .left) -> MouseEvent {
        MouseEvent(kind: .up, button: button, location: location)
    }

    private static func send(_ events: [MouseEvent], to state: inout BrowserTUIState) -> [BrowserTUIIntent] {
        events.flatMap { state.handlePixelMouse($0, imageRect: rect) }
    }

    @Test func aPressAndAReleaseAtOnePointAreOneTrueClick() {
        var state = TUIFixtures.state(.pixel)
        let sent = Self.send([Self.down(Self.cell(4, 5)), Self.up(Self.cell(4, 5))], to: &state)
        let at = Self.point(4, 5)
        #expect(sent == [.pointerDown(x: at.x, y: at.y), .pointerUp(x: at.x, y: at.y, click: true)])
        // The daemon answers a release; the person made a click, and the status line says so.
        #expect(sent.map { $0.status(forReply: "reply") } == ["reply", "human clicked viewport"])
        #expect(BrowserTUIIntent.pointerUp(x: 1, y: 1).status(forReply: "human released viewport")
            == "human released viewport")
        #expect(state.pixelDragStart == nil && state.pixelDragPoint == nil)
    }

    @Test func aDragStreamsEveryCellTheHandCrossesAndNoPointTwice() {
        var state = TUIFixtures.state(.pixel)
        let pressed = Self.send([Self.down(Self.cell(1, 2))], to: &state)
        #expect(pressed == [.pointerDown(x: 15, y: 50)])
        #expect(state.pixelDragStart == Self.cell(1, 2) && state.pixelDragPoint == Self.point(1, 2))
        // A terminal may report a drag with or without its button, and repeats a cell while the hand rests.
        let moved = Self.send(
            [
                Self.drag(Self.cell(1, 2)), Self.drag(Self.cell(2, 2)), Self.drag(Self.cell(2, 2), nil),
                Self.drag(Self.cell(9, 3), nil), Self.drag(Self.cell(9, 3)), Self.drag(Self.cell(30, 3))
            ], to: &state)
        #expect(moved == [
            .pointerDragMove(x: 25, y: 50), .pointerDragMove(x: 95, y: 70), .pointerDragMove(x: 305, y: 70)
        ])
        #expect(state.pixelDragPoint == Self.point(30, 3))
        let released = Self.send([Self.up(Self.cell(30, 3))], to: &state)
        #expect(released == [.pointerUp(x: 305, y: 70)])
        let all = pressed + moved + released
        #expect(!all.contains { intent in
            switch intent {
            case .pointerClick, .pointerDrag: true
            default: false
            }
        })
        #expect(state.pixelDragStart == nil && state.pixelDragPoint == nil)
    }

    @Test func aReleaseTheTerminalReportsWithoutMovesStillMovesThereFirst() {
        var state = TUIFixtures.state(.pixel)
        let sent = Self.send([Self.down(Self.cell(0, 0)), Self.up(Self.cell(40, 10), nil)], to: &state)
        #expect(sent == [
            .pointerDown(x: 5, y: 10), .pointerDragMove(x: 405, y: 210), .pointerUp(x: 405, y: 210)
        ])
    }

    @Test func aHeldPointerThatLeavesThePictureStaysAtItsEdge() {
        var state = TUIFixtures.state(.pixel)
        let outside = TerminalPoint(x: Self.rect.maxX + 7, y: Self.rect.minY - 4)
        let sent = Self.send(
            [Self.down(Self.cell(70, 5)), Self.drag(outside), Self.up(outside)], to: &state)
        #expect(sent == [
            .pointerDown(x: 705, y: 110), .pointerDragMove(x: 795, y: 10), .pointerUp(x: 795, y: 10)
        ])
        let frame = PixelViewTests.frame
        #expect(PixelGeometry.clampedViewportPoint(cell: outside, imageRect: Self.rect, frame: frame)
            == ABTUI.ViewportPoint(x: 795, y: 10))
        #expect(PixelGeometry.clampedViewportPoint(cell: .zero, imageRect: .zero, frame: frame) == nil)
    }

    @Test func aPressOutsideThePictureOrWithoutTheLeaseStartsNothing() {
        var state = TUIFixtures.state(.pixel)
        let outside = TerminalPoint(x: Self.rect.maxX + 1, y: Self.rect.minY)
        let missed = Self.send(
            [Self.down(outside), Self.drag(Self.cell(3, 3)), Self.up(Self.cell(3, 3))], to: &state)
        #expect(missed.isEmpty && state.pixelDragStart == nil)
        // A release of another button, or one with no press before it, releases nothing.
        #expect(Self.send([Self.up(Self.cell(3, 3), .right), Self.up(Self.cell(3, 3))], to: &state).isEmpty)

        state.apply(control: ControlStatusResult(session: .default, state: .agentControl))
        let refused = Self.send(
            [Self.down(Self.cell(3, 3)), Self.drag(Self.cell(8, 3)), Self.up(Self.cell(8, 3))],
            to: &state)
        #expect(refused.isEmpty)
        #expect(state.status == BrowserTUIState.takeoverHint)
        #expect(state.pixelDragStart == nil && state.pixelDragPoint == nil)
    }

    @Test func aPressAfterAReleaseThatNeverArrivedReleasesTheOldOneFirst() {
        var state = TUIFixtures.state(.pixel)
        let sent = Self.send(
            [Self.down(Self.cell(1, 1)), Self.drag(Self.cell(5, 1)), Self.down(Self.cell(20, 9))],
            to: &state)
        #expect(sent == [
            .pointerDown(x: 15, y: 30), .pointerDragMove(x: 55, y: 30), .pointerUp(x: 55, y: 30),
            .pointerDown(x: 205, y: 190)
        ])
        #expect(state.pixelDragStart == Self.cell(20, 9))
    }

    @Test func theHeldPointerIntentsBecomeValidHumanInputThatNamesNoPoint() throws {
        let cases: [(BrowserTUIIntent, HumanAction)] = [
            (.pointerDown(x: 417, y: 233), .mouseDown), (.pointerDragMove(x: 417, y: 233), .mouseDragMove),
            (.pointerUp(x: 417, y: 233), .mouseUp)
        ]
        let summaries: [HumanAction: String] = [
            .mouseDown: "human pressed viewport", .mouseDragMove: "human dragged viewport",
            .mouseUp: "human released viewport"
        ]
        for (intent, action) in cases {
            let params = try #require(intent.humanInput(session: .default, owner: TUIFixtures.owner))
            #expect(params.action == action && params.x == 417 && params.y == 233)
            #expect(params.toX == nil && params.button == nil && params.clickCount == nil)
            #expect(throws: Never.self) { try params.validated() }
            let encoded = try JSONValue(encoding: params)
            try CommandCatalog.validate(encoded, for: .controlHumanInput)
            #expect(try encoded.decode(HumanInputParams.self) == params)
            #expect(params.redactedSummary == summaries[action])
            #expect(intent.needsLease)
            // Only the move of a drag may be replaced by a newer one; only the release reads the page again.
            #expect(intent.isDragMove == (action == .mouseDragMove))
            #expect(intent.isMidPress == (action != .mouseUp))
        }
        #expect(!BrowserTUIIntent.pointerClick(x: 1, y: 1).isMidPress)
        // A held action takes a point inside the viewport and nothing of another action.
        var negative = HumanInputParams(session: .default, owner: .cli, action: .mouseDown)
        (negative.x, negative.y) = (-1, 4)
        #expect(#expect(throws: ABError.self) { try negative.validated() }?.message
            == "the human action mouseDown needs x of 0 or more")
        var foreign = HumanInputParams(session: .default, owner: .cli, action: .mouseDragMove)
        (foreign.x, foreign.y, foreign.toX) = (1, 4, 9)
        #expect(#expect(throws: ABError.self) { try foreign.validated() }?.message
            == "the human action mouseDragMove takes no toX")
        let pointless = HumanInputParams(session: .default, owner: .cli, action: .mouseUp)
        #expect(#expect(throws: ABError.self) { try pointless.validated() }?.message
            == "the human action mouseUp requires x")
    }

    /// When the daemon is slower than the hand, the page gets the newest position, never a stale queue of
    /// them. A press, a release and every other intent are sent, in order.
    @Test func onlyADragMoveWithANewerOneBehindItIsLeftOut() {
        let queued: [BrowserTUIIntent] = [
            .pointerDown(x: 1, y: 1), .pointerDragMove(x: 2, y: 1), .pointerDragMove(x: 3, y: 1),
            .pointerDragMove(x: 4, y: 1), .pointerUp(x: 4, y: 1), .pointerDragMove(x: 5, y: 1), .reload,
            .pointerDragMove(x: 6, y: 1)
        ]
        var backlog = IntentBacklog()
        for intent in queued { backlog.enqueue(intent) }
        #expect(backlog.count == queued.count)
        let sent = queued.filter { _ in !backlog.dequeueIsSuperseded() }
        #expect(sent == [
            .pointerDown(x: 1, y: 1), .pointerDragMove(x: 4, y: 1), .pointerUp(x: 4, y: 1),
            .pointerDragMove(x: 5, y: 1), .reload, .pointerDragMove(x: 6, y: 1)
        ])
        #expect(backlog.isEmpty)
        let emptyIsSuperseded = backlog.dequeueIsSuperseded()
        #expect(!emptyIsSuperseded)

        // Sent as fast as it is queued, every move goes through.
        var prompt = IntentBacklog()
        for intent in queued.prefix(4) {
            prompt.enqueue(intent)
            let superseded = prompt.dequeueIsSuperseded()
            #expect(!superseded)
        }
    }
}
