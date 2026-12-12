import ABCore
import ABProtocol
@testable import ABTUI
import TerminalUI
import Testing

/// Hybrid reader images: an 8-line slot whose height never changes while its picture loads, shows or
/// fails (zero layout shift), `I` and `:images`, the pure cropper, and the textarea `Ctrl+D` submit.
@Suite struct HybridReaderImageTests {
    typealias Fixture = FocusFormFixtures

    static let anchor = "AFTER_IMAGE_ANCHOR"
    static let size = TerminalSize(width: 100, height: 40)

    /// A paragraph, an image, a frame, and the sentinel paragraph below them.
    static func figurePage(url: String = "https://wiki.example/render", generation: Int = 7) -> Snapshot {
        let nodes = [
            SnapshotNode(role: "paragraph", children: [Fixture.text("The renderer draws the page in three steps.")]),
            SnapshotNode(role: "image", name: "Pipeline diagram"),
            SnapshotNode(role: "paragraph", children: [Fixture.text(anchor)])
        ]
        return Snapshot(tab: "t1", url: url, title: "Rendering", generation: generation, nodes: nodes)
    }

    /// Pixels whose red channel is the column and green channel the row.
    static func grid(width: Int, height: Int) -> RGBAImage? {
        var bytes: [UInt8] = []
        for row in 0..<height {
            for column in 0..<width {
                bytes += [UInt8(truncatingIfNeeded: column), UInt8(truncatingIfNeeded: row), 0x40, 0xFF]
            }
        }
        return RGBAImage(pixelSize: TerminalSize(width: width, height: height), rgba: bytes)
    }

    static func asset() -> ReaderImageAsset? {
        grid(width: 40, height: 20).map(ReaderImageAsset.init(rgba:))
    }

    static func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double, index: Int = 0, alt: String = "")
        -> DOMImageRect {
        DOMImageRect(
            index: index, alt: alt, x: x, y: y, width: width, height: height, viewportWidth: 8, viewportHeight: 6)
    }

    /// The pixel at `column`, `row` of `image` as red and green.
    static func pixel(_ image: RGBAImage, _ column: Int, _ row: Int) -> [UInt8] {
        let base = (row * image.pixelSize.width + column) * 4
        return Array(image.rgba[base..<(base + 2)])
    }

    /// Draws the scene and returns the 0-based screen line of the sentinel, its text, and its buffer.
    static func render(_ state: BrowserTUIState) async -> (row: Int?, buffer: CellBuffer) {
        let scene = await TUIScene.start(state, size: size)
        let lines = await Fixture.lines(of: scene.renderer)
        let buffer = await scene.renderer.buffer
        await scene.renderer.shutdown()
        return (lines.firstIndex { $0.contains(anchor) }, buffer)
    }

    // MARK: - Zero layout shift

    @Test func theTextBelowAnImageNeverMovesWhileItsPictureLoadsShowsOrFails() async throws {
        let asset = try #require(Self.asset())
        var base = Fixture.state(Self.figurePage())
        #expect(base.imageMode == .auto && base.readerImages == [0: .pending])
        base.graphics = .kitty
        var halfBlock = base
        halfBlock.readerImages[0] = .ready(asset)
        halfBlock.imageMode = .halfBlock
        var kitty = base
        kitty.readerImages[0] = .ready(asset)
        var failed = base
        failed.readerImages[0] = .failed("404")
        var rows: [Int?] = []
        var buffers: [CellBuffer] = []
        for state in [base, halfBlock, kitty, failed] {
            let drawn = await Self.render(state)
            rows.append(drawn.row)
            buffers.append(drawn.buffer)
        }
        let row = try #require(rows[0])
        print("AFTER_IMAGE_ANCHOR row \(row) in pending, half-block, kitty and failed: \(rows)")
        #expect(rows == [row, row, row, row], "Δ rows: \(rows)")
        #expect(buffers[2].kittyPlacements.count == 1 && buffers[1].kittyPlacements.isEmpty)
        #expect(buffers[1].cells.contains { $0.grapheme == "▀" })
        var off = base
        _ = off.setImageMode(.off)
        let collapsed = await Self.render(off)
        #expect(collapsed.row == row - (ReaderImageSlot.reservedRows - 1))
    }

    @Test func theSlotHeaderAndStageSayWhatTheSlotHolds() async {
        var state = Fixture.state(Self.figurePage())
        let pending = await TUIScene.start(state, size: Self.size)
        let pendingText = await pending.renderer.text
        await pending.renderer.shutdown()
        #expect(pendingText.contains("▌ ▣ Pipeline diagram · 8-row slot · loading"))
        #expect(pendingText.contains("◌ loading image… (8-row fixed slot)"))
        state.readerImages[0] = .failed("404")
        let failed = await TUIScene.start(state, size: Self.size)
        let failedText = await failed.renderer.text
        await failed.renderer.shutdown()
        #expect(failedText.contains("△ 404 · alt: Pipeline diagram"))
        #expect(!failedText.contains("┌▣") && !failedText.contains("│ ▣"))
    }

    @Test func imagesAreNumberedInDocumentOrderAndFramesAreNoImages() {
        let nodes = [
            SnapshotNode(role: "img", name: "First"), SnapshotNode(role: "iframe", name: "Ad"),
            SnapshotNode(role: "image", name: "")
        ]
        let document = ReaderDocument(
            snapshot: Snapshot(tab: "t1", url: "https://a.example/", title: "", generation: 1, nodes: nodes))
        #expect(document.blocks.map(\.imageSlot) == [
            ReaderImageSlotRef(index: 0, alt: "First"), nil, ReaderImageSlotRef(index: 1, alt: "no description")
        ])
        let off = document.rows(width: 80, focusMode: false, chromeExpanded: false, imageMode: .off)
        #expect(off.map(\.text) == ["▣ [image: First]", "[frame: Ad]", "▣ [image: no description]"])
        #expect(off.allSatisfy { $0.imageSlot == nil && $0.height == 1 })
        let auto = document.rows(width: 80, focusMode: false, chromeExpanded: false, imageMode: .auto)
        #expect(auto.map(\.height) == [8, 1, 8])
        #expect(ReaderDocument.maxScrollTop(heights: [1, 1, 8, 1], viewportHeight: 5) == 3)
        #expect(ReaderDocument.maxScrollTop(heights: [1, 1, 8], viewportHeight: 5) == 2)
        #expect(ReaderDocument.maxScrollTop(heights: [1, 1, 1, 1], viewportHeight: 3) == 1)
    }

    @Test func theScrollRangeCountsEverySlotLine() {
        var state = Fixture.state(Self.figurePage())
        state.setReaderViewport(width: 80, height: 5)
        #expect(state.readerLineCount == 4 && state.readerSlotRows == [1])
        // Eleven lines in a pane of five: G scrolls past the slot so the last line shows.
        #expect(state.readerMaxScrollTop == 2)
        _ = state.setImageMode(.off)
        #expect(state.readerSlotRows.isEmpty && state.readerMaxScrollTop == 0)
    }

    /// Tab to a button below the slot scrolls by lines: the slot's eight lines would hide it otherwise.
    @Test func focusBelowASlotScrollsTheElementIntoView() {
        var page = Self.figurePage()
        page.nodes.append(SnapshotNode(role: "button", name: "Next", ref: .element(1)))
        var state = Fixture.state(page)
        state.setReaderViewport(width: 80, height: 6)
        #expect(state.readerLineCount == 5 && state.readerScrollTop == 0)
        #expect(state.handle(Fixture.key(.tab)) == .handled() && state.focusedRowID == "@e1")
        // Rows 2 to 4 (blank, sentinel, button) are three lines; the slot above them would make eleven.
        #expect(state.readerScrollTop == 2)
    }

    @Test func theBottomOfThePageShowsBelowASlotTallerThanTheRest() async {
        var page = Self.figurePage()
        page.nodes.append(SnapshotNode(role: "button", name: "Next", ref: .element(1)))
        let scene = await TUIScene.start(Fixture.state(page), size: TerminalSize(width: 80, height: 12))
        await scene.renderer.type("G")
        let text = await scene.renderer.text
        await scene.renderer.shutdown()
        #expect(scene.store.state.readerScrollTop == scene.store.state.readerMaxScrollTop)
        #expect(text.contains("[ Next · e1 ]") && text.contains(Self.anchor), "\(text)")
    }

    // MARK: - Keys and commands

    @Test func capitalITogglesInlineImagesInTheReader() {
        var state = Fixture.state(Self.figurePage())
        let press = TerminalUI.KeyPress(key: .character("I"), modifiers: .shift)
        #expect(state.handle(press) == .handled([]))
        #expect(state.imageMode == .off && state.status == "inline images: off")
        state.readerImages[0] = .failed("outside viewport")
        #expect(state.handle(press) == .handled([.loadReaderImages]))
        #expect(state.imageMode == .auto && state.status == "inline images: auto")
        #expect(state.readerImages == [0: .pending] && state.wantsReaderImages)
        #expect(!BrowserTUIIntent.loadReaderImages.needsLease)
        _ = state.admit(.setMode(.semantic))
        #expect(state.handle(press) == .ignored && state.imageMode == .auto)
    }

    @Test func theImagesCommandParsesAndSetsTheMode() {
        #expect(TUICommandLine.parse("images", rows: []) == .images(nil))
        #expect(TUICommandLine.parse("images auto", rows: []) == .images(.auto))
        #expect(TUICommandLine.parse("images HALF-BLOCK", rows: []) == .images(.halfBlock))
        #expect(TUICommandLine.parse("images off", rows: []) == .images(.off))
        #expect(TUICommandLine.parse("images big", rows: []) == .failure(TUICommandLine.imagesUsage))
        var state = Fixture.state(Self.figurePage())
        let steps: [(String, ReaderImageMode)] = [
            ("images off", .off), ("images half-block", .halfBlock), ("images", .off), ("images", .auto)
        ]
        for (line, mode) in steps {
            state.prompt = .command
            state.promptText = line
            let intents: [BrowserTUIIntent] = mode == .off ? [] : [.loadReaderImages]
            #expect(state.submitPrompt() == intents, "\(line)")
            #expect(state.imageMode == mode && state.status == "inline images: \(mode.rawValue)", "\(line)")
        }
        #expect(TUIHelp.lines.contains { $0.contains("images [auto|half-block|off]") })
        #expect(TUIHelp.lines.contains { $0.hasPrefix("  I ") })
    }

    // MARK: - Navigation and stale loads

    @Test func anotherPageClearsThePicturesAndStaleLoadsAreDropped() throws {
        let asset = try #require(Self.asset())
        var state = Fixture.state(Self.figurePage())
        let epoch = state.readerImageEpoch
        let fresh = state.applyReaderImages([0: .ready(asset)], url: state.url, generation: 7, epoch: epoch)
        #expect(fresh)
        state.apply(snapshot: Self.figurePage(generation: 8))
        #expect(state.readerImages == [0: .ready(asset)])
        state.apply(snapshot: Self.figurePage(url: "https://wiki.example/other", generation: 9))
        #expect(state.readerImages == [0: .pending] && state.readerImageEpoch == epoch + 1)
        let oldPage = state.applyReaderImages([0: .ready(asset)], url: state.url, generation: 9, epoch: epoch)
        let oldURL = state.applyReaderImages(
            [0: .ready(asset)], url: "https://wiki.example/render", generation: 9, epoch: epoch + 1)
        #expect(!oldPage && !oldURL)
        #expect(state.readerImages == [0: .pending])
    }

    // MARK: - Cropper

    @Test func theCropperCutsExactPixels() throws {
        let screenshot = try #require(Self.grid(width: 8, height: 6))
        let asset = try #require(ReaderImageCropper.crop(screenshot, rect: Self.rect(2, 1, 3, 2)))
        #expect(asset.pixelWidth == 3 && asset.pixelHeight == 2)
        #expect(Self.pixel(asset.rgba, 0, 0) == [2, 1] && Self.pixel(asset.rgba, 2, 1) == [4, 2])
        #expect(asset.kitty.format == .rgba32 && asset.kitty.pixelSize == TerminalSize(width: 3, height: 2))
        #expect(asset.kitty.bytes == asset.rgba.rgba)
        #expect(asset.kitty.contentHash == PixelGeometry.contentHash(asset.rgba.rgba))
    }

    @Test func theCropperScalesByTheDevicePixelRatioAndClampsToTheEdges() throws {
        let retina = try #require(Self.grid(width: 16, height: 12))
        let doubled = try #require(ReaderImageCropper.crop(retina, rect: Self.rect(2, 1, 3, 2)))
        #expect(doubled.pixelWidth == 6 && doubled.pixelHeight == 4)
        #expect(Self.pixel(doubled.rgba, 0, 0) == [4, 2] && Self.pixel(doubled.rgba, 5, 3) == [9, 5])
        let screenshot = try #require(Self.grid(width: 8, height: 6))
        let edge = try #require(ReaderImageCropper.crop(screenshot, rect: Self.rect(6, 4, 5, 5)))
        #expect(edge.pixelWidth == 2 && edge.pixelHeight == 2 && Self.pixel(edge.rgba, 1, 1) == [7, 5])
        let above = try #require(ReaderImageCropper.crop(screenshot, rect: Self.rect(-2, -3, 4, 5)))
        #expect(above.pixelWidth == 2 && above.pixelHeight == 2 && Self.pixel(above.rgba, 0, 0) == [0, 0])
    }

    @Test func theCropperRejectsDegenerateRectsAndShrinksWidePictures() throws {
        let screenshot = try #require(Self.grid(width: 8, height: 6))
        #expect(ReaderImageCropper.crop(screenshot, rect: Self.rect(20, 1, 3, 2)) == nil)
        #expect(ReaderImageCropper.crop(screenshot, rect: Self.rect(2, 1, 1, 3)) == nil)
        #expect(ReaderImageCropper.crop(screenshot, rect: Self.rect(7, 5, 3, 3)) == nil)
        var zeroViewport = Self.rect(2, 1, 3, 2)
        zeroViewport.viewportWidth = 0
        #expect(ReaderImageCropper.crop(screenshot, rect: zeroViewport) == nil)
        let wide = try #require(Self.grid(width: 640, height: 10))
        var whole = Self.rect(0, 0, 640, 10)
        whole.viewportWidth = 640
        whole.viewportHeight = 10
        let shrunk = try #require(ReaderImageCropper.crop(wide, rect: whole))
        #expect(shrunk.pixelWidth == ReaderImageSlot.maximumPixelWidth && shrunk.pixelHeight == 5)
    }

    @Test func slotsMatchTheirImageByAltThenByNumber() throws {
        let screenshot = try #require(Self.grid(width: 8, height: 6))
        let slots = [
            ReaderImageSlotRef(index: 0, alt: "Logo"), ReaderImageSlotRef(index: 1, alt: "Chart"),
            ReaderImageSlotRef(index: 2, alt: "Gone")
        ]
        let rects = [Self.rect(0, 0, 2, 2, index: 0, alt: "Chart"), Self.rect(20, 0, 3, 3, index: 1, alt: "Logo")]
        let matched = ReaderImageCropper.match(slots, rects: rects)
        #expect(matched[0]?.index == 1 && matched[1]?.index == 0 && matched[2] == nil)
        let results = ReaderImageCropper.results(for: slots, rects: rects, screenshot: screenshot)
        #expect(results[0] == .failed("outside viewport") && results[2] == .failed("image unavailable"))
        guard case .ready(let chart)? = results[1] else {
            Issue.record("the chart was not cropped")
            return
        }
        #expect(chart.pixelWidth == 2 && chart.pixelHeight == 2)
    }

    // MARK: - Textarea

    @Test func theTextareaSubmitsOnControlDAndOnControlReturn() {
        for press in [Fixture.key(.character("d"), .control), Fixture.key(.return, .control)] {
            var state = Fixture.state(Fixture.form())
            state.focusedRowID = "@e6"
            _ = state.activateFocusedRow()
            #expect(state.handle(Fixture.key(.character("!"))) == .handled())
            #expect(state.handle(press).intents == [.fill(ref: 6, text: Redacted("Hello!"))], "\(press)")
            #expect(state.prompt == .idle && state.promptText.isEmpty)
        }
    }
}

extension BrowserTUIState {
    /// The state with inline images set to `mode`, laid out again.
    func withImageMode(_ mode: ReaderImageMode) -> Self {
        var state = self
        _ = state.setImageMode(mode)
        return state
    }
}
