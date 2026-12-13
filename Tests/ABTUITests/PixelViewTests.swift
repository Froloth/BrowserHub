import ABCore
import ABProtocol
import ABTUI
import TerminalUI
import Testing

/// The Level 2 pixel view: the size of the picture and what the mouse over it asks of the page.
@Suite struct PixelViewTests {
    static let frame = PixelFrame(TUIFixtures.screencast()) ?? PixelFrame(
        sequence: 0, image: KittyImageData(contentHash: 0, bytes: [], format: .png, pixelSize: .zero),
        viewportWidth: 0, viewportHeight: 0)

    // MARK: - Geometry

    @Test func aFrameKeepsItsShapeInsideThePane() {
        let landscape = TerminalSize(width: 400, height: 300)
        #expect(PixelGeometry.fit(pixelSize: landscape, in: TerminalSize(width: 118, height: 34)) == TerminalSize(
            width: 90, height: 34))
        #expect(PixelGeometry.fit(pixelSize: landscape, in: TerminalSize(width: 40, height: 34)) == TerminalSize(
            width: 40, height: 15))
        #expect(PixelGeometry.fit(pixelSize: landscape, in: .zero) == .zero)
        #expect(PixelGeometry.fit(pixelSize: .zero, in: TerminalSize(width: 10, height: 10)) == .zero)
        #expect(PixelGeometry.fit(pixelSize: TerminalSize(width: 4000, height: 10), in: TerminalSize(
            width: 20, height: 5)).height == 1)
    }

    @Test func frameLimitsFollowThePaneAndStayInTheProtocolRange() {
        #expect(PixelGeometry.frameLimits(for: TerminalSize(width: 118, height: 34)) == TerminalSize(
            width: 1180, height: 680))
        #expect(PixelGeometry.frameLimits(for: .zero) == TerminalSize(width: 16, height: 16))
        #expect(PixelGeometry.frameLimits(for: TerminalSize(width: 9000, height: 9000)) == TerminalSize(
            width: 4096, height: 4096))
        let params = TUIRequests.screencastStart(session: .default, cells: TerminalSize(width: 118, height: 34))
        #expect(params.action == .start)
        #expect(params.maxWidth == 1180 && params.maxHeight == 680)
        #expect(throws: Never.self) { try params.validated() }
    }

    @Test func aCellMapsToTheViewportPointUnderItsMiddle() {
        let rect = TerminalRect(x: 1, y: 4, width: 80, height: 30)
        // The frame shows a viewport of 800 by 600 CSS pixels: ten by twenty per cell.
        #expect(PixelGeometry.viewportPoint(cell: TerminalPoint(x: 1, y: 4), imageRect: rect, frame: Self.frame)
            == ViewportPoint(x: 5, y: 10))
        #expect(PixelGeometry.viewportPoint(cell: TerminalPoint(x: 80, y: 33), imageRect: rect, frame: Self.frame)
            == ViewportPoint(x: 795, y: 590))
        #expect(PixelGeometry.viewportPoint(cell: TerminalPoint(x: 81, y: 4), imageRect: rect, frame: Self.frame)
            == nil)
        #expect(PixelGeometry.viewportPoint(cell: TerminalPoint(x: 0, y: 4), imageRect: rect, frame: Self.frame)
            == nil)
        #expect(PixelGeometry.viewportPoint(cell: .zero, imageRect: .zero, frame: Self.frame) == nil)
    }

    @Test func onlyAPressAndTheWheelBecomeIntents() {
        let rect = TerminalRect(x: 0, y: 0, width: 80, height: 30)
        let cell = TerminalPoint(x: 40, y: 15)
        func intent(_ kind: MouseEvent.Kind, _ button: TerminalUI.MouseButton?) -> BrowserTUIIntent? {
            PixelGeometry.intent(
                for: MouseEvent(kind: kind, button: button, location: cell), imageRect: rect, frame: Self.frame)
        }
        #expect(intent(.down, .left) == .pointerClick(x: 405, y: 310))
        #expect(intent(.scroll, .wheelDown) == .pointerScroll(x: 405, y: 310, deltaY: 100))
        #expect(intent(.scroll, .wheelUp) == .pointerScroll(x: 405, y: 310, deltaY: -100))
        #expect(intent(.up, .left) == nil)
        #expect(intent(.drag, .left) == nil)
        #expect(intent(.move, nil) == nil)
        #expect(intent(.down, .right) == nil)
        #expect(intent(.down, .middle) == nil)
    }

    @Test func aScreencastAnswerBecomesAFrameOnlyWhenItCarriesOne() {
        #expect(Self.frame.sequence == 1)
        #expect(Self.frame.image.format == .png)
        #expect(Self.frame.image.pixelSize == TerminalSize(width: 400, height: 300))
        #expect(Self.frame.image.contentHash == PixelGeometry.contentHash(Self.frame.image.bytes))
        #expect(Self.frame.viewportWidth == 800 && Self.frame.viewportHeight == 600)
        #expect(PixelFrame(ScreencastResult(tab: .first, active: true, sequence: 0)) == nil)
        var broken = TUIFixtures.screencast()
        broken.imageBase64 = "not base64 !"
        #expect(PixelFrame(broken) == nil)
        var unsized = TUIFixtures.screencast()
        unsized.pixelWidth = 0
        #expect(PixelFrame(unsized) == nil)
        var bare = TUIFixtures.screencast()
        bare.viewportWidth = nil
        bare.viewportHeight = .nan
        #expect(PixelFrame(bare)?.viewportWidth == 400)
        #expect(PixelFrame(bare)?.viewportHeight == 300)
        #expect(PixelFrame(TUIFixtures.screencast(sequence: 2)) != Self.frame)
        #expect(PixelGeometry.contentHash([]) == 0xCBF2_9CE4_8422_2325)
    }

    // MARK: - Mouse forwarding through the view

    @Test(arguments: TUIFixtures.sizes)
    func aClickAndAWheelTurnOnThePictureGoToThePage(_ size: TerminalSize) async throws {
        let scene = await TUIScene.start(.pixel, size: size)
        let rect = try #require(await scene.renderer.buffer.kittyPlacements.first?.cellRect)
        let cell = TerminalPoint(x: rect.minX + rect.width / 2, y: rect.minY + rect.height / 2)
        let expected = try #require(PixelGeometry.viewportPoint(cell: cell, imageRect: rect, frame: Self.frame))
        await scene.renderer.click(x: cell.x, y: cell.y)
        await scene.renderer.scroll(notches: 2, x: cell.x, y: cell.y)
        await scene.renderer.scroll(notches: -1, x: cell.x, y: cell.y)
        await scene.renderer.send(
            .mouse(MouseEvent(kind: .move, button: nil, location: cell)),
            .mouse(MouseEvent(kind: .drag, button: .left, location: cell)))
        await scene.renderer.shutdown()
        #expect((0..<800).contains(expected.x) && (0..<600).contains(expected.y))
        // A click is the press and the release the hand made, at one point. A drag event with no press
        // before it asks for nothing.
        #expect(scene.recorder.intents.dropFirst() == [
            .pointerDown(x: expected.x, y: expected.y),
            .pointerUp(x: expected.x, y: expected.y, click: true),
            .pointerScroll(x: expected.x, y: expected.y, deltaY: 100),
            .pointerScroll(x: expected.x, y: expected.y, deltaY: 100),
            .pointerScroll(x: expected.x, y: expected.y, deltaY: -100)
        ])
    }

    @Test func thePictureForwardsNothingWithoutTheLease() async throws {
        var state = TUIFixtures.state(.pixel)
        state.apply(control: ControlStatusResult(session: .default, state: .agentControl))
        let scene = await TUIScene.start(state, size: TUIFixtures.sizes[0])
        let rect = try #require(await scene.renderer.buffer.kittyPlacements.first?.cellRect)
        await scene.renderer.click(x: rect.minX + 3, y: rect.minY + 3)
        await scene.renderer.scroll(notches: 1, x: rect.minX + 3, y: rect.minY + 3)
        let prompt = await scene.renderer.line(39)
        await scene.renderer.shutdown()
        #expect(prompt == BrowserTUIState.takeoverHint)
        #expect(scene.recorder.intents.allSatisfy { !$0.needsLease })
    }

    @Test func arrowKeysScrollThePageInThePixelView() async {
        let scene = await TUIScene.start(.pixel, size: TUIFixtures.sizes[0])
        await scene.renderer.press(.downArrow)
        await scene.renderer.press(.pageUp)
        await scene.renderer.shutdown()
        #expect(scene.recorder.intents.dropFirst() == [
            .pointerScroll(x: 400, y: 300, deltaY: 40), .pointerScroll(x: 400, y: 300, deltaY: -400)
        ])
    }

    @Test func aNewFrameReplacesThePicture() async {
        let scene = await TUIScene.start(.pixel, size: TUIFixtures.sizes[0])
        let first = await scene.renderer.buffer.kittyPlacements.first?.image.contentHash
        scene.store.commit { $0.apply(screencast: TUIFixtures.screencast(sequence: 2)) }
        await scene.renderer.settle()
        let second = await scene.renderer.buffer.kittyPlacements.first?.image.contentHash
        scene.store.commit { $0.apply(screencast: ScreencastResult(tab: .first, active: false, sequence: 0)) }
        await scene.renderer.settle()
        let stopped = await scene.renderer.buffer.kittyPlacements
        await scene.renderer.shutdown()
        #expect(first != nil && second != nil && first != second)
        #expect(stopped.isEmpty)
    }
}
