import ABCore
import ABProtocol
import Foundation
import Testing

/// The optional `images` of a `page.screenshot` answer: the rects of the page's `<img>` elements an inline
/// screenshot carries. Request params and the frozen schema do not change.
@Suite struct ScreenshotImageRectsTests {
    static let logo = PageImageRect(
        index: 0, alt: "Logo", x: 10, y: 30.5, width: 40, height: 20, viewportWidth: 1280, viewportHeight: 720)

    @Test func anInlineAnswerRoundTripsItsImageRects() throws {
        let result = PageScreenshotResult(
            tab: "t1", url: "https://a.test/", generation: 3, bytes: 12, base64: "iVBORw0K", images: [Self.logo])
        let decoded = try JSONCoding.decode(PageScreenshotResult.self, from: JSONCoding.encode(result))
        #expect(decoded == result && decoded.images == [Self.logo])
        let wire = try JSONValue(encoding: result)
        let first = wire["images"]?.arrayValue?.first
        #expect(first?["alt"] == "Logo" && first?["y"] == .number(30.5))
    }

    @Test func anAnswerWithoutImagesKeepsItsShape() throws {
        let file = PageScreenshotResult(tab: "t1", url: "https://a.test/", generation: 3, path: "/tmp/s.png", bytes: 12)
        let wire = try JSONValue(encoding: file)
        #expect(wire["images"] == nil)
        guard case .object(let fields) = wire else {
            Issue.record("the answer is not an object")
            return
        }
        #expect(Set(fields.keys) == ["tab", "url", "generation", "path", "bytes"])
        // An answer from a daemon without the field still decodes.
        let old: JSONValue = ["tab": "t1", "url": "https://a.test/", "generation": 3, "bytes": 12, "base64": "AA=="]
        #expect(try old.decode(PageScreenshotResult.self).images == nil)
    }

    @Test func theRequestParamsAreUnchanged() throws {
        let params = PageScreenshotParams(session: .default, fullPage: false, inline: true)
        try CommandCatalog.validate(try JSONValue(encoding: params), for: .pageScreenshot)
        let names = CommandCatalog.descriptor(for: .pageScreenshot).parameters.map(\.name)
        #expect(names == ["session", "tab", "outputPath", "fullPage", "inline"])
    }
}
