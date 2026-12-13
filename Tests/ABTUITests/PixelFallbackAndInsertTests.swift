import ABCore
import ABProtocol
import ABTUI
import Foundation
import TerminalUI
import Testing

/// Real PNG files for the decoder: RGBA, 8 bits, the image data in stored (uncompressed) deflate blocks.
enum PNGFixture {
    /// `width` by `height` pixels that fade from blue at the top to red at the bottom, so the two halves
    /// of every half block differ once the picture is scaled down.
    static func gradient(width: Int, height: Int) -> [UInt8] {
        var raw: [UInt8] = []
        for row in 0..<height {
            raw.append(0)
            let red = UInt8(row * 255 / max(1, height - 1))
            for _ in 0..<width {
                raw += [red, 0, 255 - red, 255]
            }
        }
        var file: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        file += chunk("IHDR", bigEndian(width) + bigEndian(height) + [8, 6, 0, 0, 0])
        file += chunk("IDAT", zlibStored(raw))
        file += chunk("IEND", [])
        return file
    }

    static func screencast(width: Int = 400, height: Int = 300, sequence: Int = 1) -> ScreencastResult {
        var result = ScreencastResult(tab: .first, active: true, sequence: sequence)
        result.imageBase64 = Data(gradient(width: width, height: height)).base64EncodedString()
        result.pixelWidth = width
        result.pixelHeight = height
        result.viewportWidth = Double(width * 2)
        result.viewportHeight = Double(height * 2)
        return result
    }

    private static func bigEndian(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    private static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
        let body = Array(type.utf8) + data
        return bigEndian(data.count) + body + bigEndian(Int(crc32(body)))
    }

    private static func zlibStored(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01]
        var start = 0
        repeat {
            let count = min(65_535, data.count - start)
            out.append(start + count >= data.count ? 1 : 0)
            out += [UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8((~count >> 8) & 0xFF)]
            out += data[start..<(start + count)]
            start += count
        } while start < data.count
        var low: UInt32 = 1
        var high: UInt32 = 0
        for byte in data {
            low = (low + UInt32(byte)) % 65_521
            high = (high + low) % 65_521
        }
        return out + bigEndian(Int(high << 16 | low))
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }
}

/// The pixel view without Kitty graphics, keys sent straight to the page, and the right button and drags.
@Suite struct PixelFallbackAndInsertTests {
    static func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> TerminalUI.KeyPress {
        TerminalUI.KeyPress(key: key, modifiers: modifiers)
    }

    static func halfBlockState(_ screencast: ScreencastResult = PNGFixture.screencast()) -> BrowserTUIState {
        var state = TUIFixtures.state(.pixel)
        _ = state.setGraphics(.halfBlock)
        state.apply(screencast: screencast)
        return state
    }

    // MARK: - Half blocks

    @Test func aRealPNGFrameIsDecodedOnlyForHalfBlocks() throws {
        let kitty = try #require(PixelFrame(PNGFixture.screencast()))
        #expect(kitty.rgba == nil)
        let state = Self.halfBlockState()
        let rgba = try #require(state.pixel?.rgba)
        #expect(rgba.pixelSize == TerminalSize(width: 400, height: 300))
        #expect(Array(rgba.rgba.prefix(8)) == [0, 0, 255, 255, 0, 0, 255, 255])
        #expect(PixelGeometry.frameLimits(for: TerminalSize(width: 118, height: 34), graphics: .halfBlock)
            == TerminalSize(width: 236, height: 136))
        #expect(PixelGeometry.frameLimits(for: .zero, graphics: .halfBlock) == TerminalSize(width: 16, height: 16))
        let start = TUIRequests.screencastStart(
            session: .default, cells: TerminalSize(width: 118, height: 34), graphics: .halfBlock)
        #expect(start.maxWidth == 236 && start.maxHeight == 136)
    }

    @Test(arguments: TUIFixtures.sizes)
    func halfBlocksDrawTheFrameWithTextCells(_ size: TerminalSize) async {
        let scene = await TUIScene.start(Self.halfBlockState(), size: size)
        let text = await scene.renderer.text
        let placements = await scene.renderer.buffer.kittyPlacements
        let top = await scene.renderer.line(4)
        await scene.renderer.shutdown()
        #expect(placements.isEmpty)
        #expect(text.contains("┌─ Page (pixel) "))
        #expect(top.dropFirst().hasPrefix("▀▀▀▀▀▀▀▀"))
    }

    @Test func aFrameThatIsNoPNGWaitsForAValidOne() async {
        var state = TUIFixtures.state(.pixel)
        _ = state.setGraphics(.halfBlock)
        let scene = await TUIScene.start(state)
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(state.pixel != nil && state.pixel?.rgba == nil)
        #expect(text.contains("waiting for a valid PNG frame…"))
    }

    @Test func theGraphicsCommandSwitchesTheProtocol() {
        var state = TUIFixtures.state(.pixel)
        state.apply(screencast: PNGFixture.screencast())
        state.prompt = .command
        state.promptText = "graphics half"
        #expect(state.submitPrompt() == [.setGraphics(.halfBlock)])
        #expect(state.graphics == .halfBlock && state.pixel?.rgba != nil)
        #expect(TUICommandLine.parse("graphics half-block", rows: []) == .graphics(.halfBlock, force: false))
        #expect(TUICommandLine.parse("graphics sixel", rows: []) == .failure(TUICommandLine.graphicsUsage))
        #expect(state.setGraphics(.kitty) == [.setGraphics(.kitty)])
        #expect(state.pixel?.rgba == nil)
        #expect(state.setGraphics(.kitty).isEmpty)
        #expect(!BrowserTUIIntent.setGraphics(.kitty).needsLease)
    }

    // MARK: - Pixel insert

    @Test func iSendsEveryKeyToThePageAndKeepsNothing() {
        var state = TUIFixtures.state(.pixel)
        #expect(state.handle(Self.key(.character("i"))) == .handled())
        #expect(state.prompt == .pixelInsert)
        let presses: [(TerminalUI.KeyPress, String)] = [
            (Self.key(.character("h")), "h"), (Self.key(.character("Q"), .shift), "Q"), (Self.key(.return), "Enter"),
            (Self.key(.backtab), "Shift+Tab"), (Self.key(.character("a"), .control), "Control+a"),
            (Self.key(.upArrow), "ArrowUp"), (Self.key(.delete), "Backspace"), (Self.key(.space), "Space"),
            (Self.key(.character("q")), "q"), (Self.key(.character(":")), ":")
        ]
        for (press, spec) in presses {
            #expect(state.handle(press) == .handled([.press(key: spec, ref: nil)]))
        }
        let accented = Character("e\u{301}")
        #expect(state.handle(Self.key(.character(accented))) == .handled([.insertText(Redacted("e\u{301}"))]))
        #expect(state.promptText.isEmpty && state.mode == .pixel && state.prompt == .pixelInsert)
        #expect(state.status.isEmpty)
        #expect(state.handle(Self.key(.character("]"), .control)) == .handled())
        #expect(state.prompt == .idle && state.status == "left pixel insert mode")
        _ = state.handle(Self.key(.character("i")))
        #expect(state.handle(Self.key(.escape)) == .handled())
        #expect(state.prompt == .idle)
    }

    /// The daemon answers a typed key after the person may already have pressed Esc. That late answer
    /// must not replace "left pixel insert mode"; other actions still report their summary.
    @Test func aLateAnswerToATypedKeyLeavesTheStatusLineAlone() {
        var state = TUIFixtures.state(.pixel)
        _ = state.handle(Self.key(.character("i")))
        #expect(state.handle(Self.key(.character("m"))) == .handled([.press(key: "m", ref: nil)]))
        let typedIntoPage = state.isTypingIntoPage
        #expect(typedIntoPage)
        _ = state.handle(Self.key(.escape))
        #expect(!state.isTypingIntoPage)
        state.isBusy = true
        state.finishHumanInput(summary: "human typed 1 chars into the page [redacted]", typedIntoPage: typedIntoPage)
        #expect(state.status == "left pixel insert mode" && !state.isBusy)
        state.finishHumanInput(summary: "human clicked viewport (10, 20)", typedIntoPage: false)
        #expect(state.status == "human clicked viewport (10, 20)")
    }

    @Test func pixelInsertNeedsTheLeaseAndThePixelView() {
        var state = TUIFixtures.state(.pixel)
        state.apply(control: ControlStatusResult(session: .default, state: .agentControl))
        #expect(state.handle(Self.key(.character("i"))) == .handled())
        #expect(state.prompt == .idle && state.status == BrowserTUIState.takeoverHint)
        var text = TUIFixtures.state(.populated)
        #expect(text.handle(Self.key(.character("i"))) == .ignored)
        // Losing the lease ends insert mode.
        var held = TUIFixtures.state(.pixel)
        _ = held.handle(Self.key(.character("i")))
        held.apply(control: ControlStatusResult(session: .default, state: .agentControl))
        #expect(held.prompt == .idle)
    }

    @Test func aSecretTypedInPixelInsertModeIsNeverShown() async {
        let scene = await TUIScene.start(.pixel, size: TUIFixtures.sizes[0])
        await scene.renderer.type("i")
        let banner = await scene.renderer.line(39)
        await scene.renderer.type(TUIFixtures.secret)
        let cells = await scene.renderer.text
        let written = await scene.renderer.writtenText
        let tree = await scene.renderer.debugTree
        await scene.renderer.shutdown()
        #expect(banner == BrowserTUIState.pixelInsertBanner)
        let sent = scene.recorder.intents.dropFirst().compactMap { intent -> String? in
            guard case let .press(key, nil) = intent else { return nil }
            return key
        }
        #expect(sent.joined() == TUIFixtures.secret)
        #expect(scene.store.state.promptText.isEmpty)
        for surface in [cells, written, tree, scene.store.state.status] {
            #expect(!surface.contains(TUIFixtures.secret) && !surface.contains("hunter2"))
        }
    }

    // MARK: - Pointer

    @Test func theRightButtonAndADragGoToThePage() async throws {
        let scene = await TUIScene.start(.pixel, size: TUIFixtures.sizes[0])
        let rect = try #require(await scene.renderer.buffer.kittyPlacements.first?.cellRect)
        let frame = try #require(scene.store.state.pixel)
        let from = TerminalPoint(x: rect.minX + 2, y: rect.minY + 2)
        let end = TerminalPoint(x: rect.minX + 20, y: rect.minY + 10)
        let start = try #require(PixelGeometry.viewportPoint(cell: from, imageRect: rect, frame: frame))
        let stop = try #require(PixelGeometry.viewportPoint(cell: end, imageRect: rect, frame: frame))
        await scene.renderer.send(
            .mouse(MouseEvent(kind: .down, button: .right, location: from)),
            .mouse(MouseEvent(kind: .down, button: .middle, location: from)),
            .mouse(MouseEvent(kind: .down, button: .left, location: from)),
            .mouse(MouseEvent(kind: .drag, button: .left, location: end)),
            .mouse(MouseEvent(kind: .up, button: .left, location: end)))
        await scene.renderer.shutdown()
        // The left button is sent as it is worked: no click at the press, no line drawn after the release.
        #expect(scene.recorder.intents.dropFirst() == [
            .pointerButtonClick(x: start.x, y: start.y, button: .right),
            .pointerButtonClick(x: start.x, y: start.y, button: .middle),
            .pointerDown(x: start.x, y: start.y),
            .pointerDragMove(x: stop.x, y: stop.y),
            .pointerUp(x: stop.x, y: stop.y)
        ])
        #expect(scene.store.state.pixelDragStart == nil && scene.store.state.pixelDragPoint == nil)
    }

    @Test func pointerAndTextIntentsBecomeValidHumanInput() throws {
        let from = ABTUI.ViewportPoint(x: 10, y: 20)
        let to = ABTUI.ViewportPoint(x: 300, y: 400)
        let dragged = BrowserTUIIntent.pointerDrag(from: from, to: to)
        let drag = try #require(dragged.humanInput(session: .default, owner: .cli))
        #expect(drag.action == .mouseDrag && drag.x == 10 && drag.y == 20 && drag.toX == 300 && drag.toY == 400)
        let right = BrowserTUIIntent.pointerButtonClick(x: 5, y: 6, button: .right)
        let click = try #require(right.humanInput(session: .default, owner: .cli))
        #expect(click.action == .mouseClick && click.button == .right)
        let text = try #require(BrowserTUIIntent.insertText(Redacted(TUIFixtures.secret)).humanInput(
            session: .default, owner: .cli))
        #expect(text.action == .insertText && text.text?.expose() == TUIFixtures.secret)
        for params in [drag, click, text] {
            #expect(throws: Never.self) { try params.validated() }
            #expect(!params.redactedSummary.contains(TUIFixtures.secret))
        }
        #expect(BrowserTUIIntent.insertText(Redacted("x")).needsLease)
        #expect(BrowserTUIState.keySpec(for: Self.key(.character("e\u{301}"))) == nil)
        // ABCore has no names for function keys, so they do not reach the page.
        #expect(BrowserTUIState.keySpec(for: Self.key(.function(5))) == nil)
    }
}
