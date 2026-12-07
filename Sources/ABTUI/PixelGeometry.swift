public import ABProtocol
import Foundation
public import TerminalUI

/// A point of the page viewport in CSS pixels.
public struct ViewportPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One screencast frame, ready for the Kitty graphics protocol.
public struct PixelFrame: Sendable {
    public var sequence: Int
    public var image: KittyImageData
    /// The page viewport the picture shows, in CSS pixels.
    public var viewportWidth: Double
    public var viewportHeight: Double

    public init(sequence: Int, image: KittyImageData, viewportWidth: Double, viewportHeight: Double) {
        self.sequence = sequence
        self.image = image
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
    }

    /// Decodes the frame of a `page.screencast` answer. Nil when the answer carries no usable frame.
    public init?(_ result: ScreencastResult) {
        guard let encoded = result.imageBase64, let data = Data(base64Encoded: encoded), !data.isEmpty,
            let pixelWidth = result.pixelWidth, let pixelHeight = result.pixelHeight, pixelWidth > 0, pixelHeight > 0
        else { return nil }
        let bytes = [UInt8](data)
        self.sequence = result.sequence
        self.image = KittyImageData(
            contentHash: PixelGeometry.contentHash(bytes), bytes: bytes, format: .png,
            pixelSize: TerminalSize(width: pixelWidth, height: pixelHeight))
        self.viewportWidth = PixelGeometry.positive(result.viewportWidth) ?? Double(pixelWidth)
        self.viewportHeight = PixelGeometry.positive(result.viewportHeight) ?? Double(pixelHeight)
    }
}

extension PixelFrame: Equatable {
    /// Frames are the same when they show the same bytes of the same viewport. The hash and the length
    /// stand in for the bytes, so comparing two frames does not walk two images.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sequence == rhs.sequence && lhs.image.contentHash == rhs.image.contentHash
            && lhs.image.bytes.count == rhs.image.bytes.count && lhs.image.pixelSize == rhs.image.pixelSize
            && lhs.viewportWidth == rhs.viewportWidth && lhs.viewportHeight == rhs.viewportHeight
    }
}

/// The arithmetic of the pixel view: how large the picture is in cells, and which point of the page a
/// cell stands for.
public enum PixelGeometry {
    /// Pixels assumed per terminal cell. A cell is twice as high as it is wide.
    public static let cellPixels = TerminalSize(width: 10, height: 20)
    /// CSS pixels one notch of the wheel scrolls.
    public static let wheelNotch = 100.0
    static let frameLimit = 16...4096

    /// The cells a picture of `pixelSize` takes inside `available`, keeping its shape. Whole-number
    /// arithmetic, so the same picture in the same pane always takes the same cells.
    public static func fit(pixelSize: TerminalSize, in available: TerminalSize) -> TerminalSize {
        guard pixelSize.width > 0, pixelSize.height > 0, available.width > 0, available.height > 0 else {
            return .zero
        }
        // A picture is `width / cellPixels.width` cells wide and `height / cellPixels.height` cells high.
        let wide = pixelSize.width * cellPixels.height
        let high = pixelSize.height * cellPixels.width
        if available.width * high <= available.height * wide {
            return TerminalSize(width: available.width, height: max(1, available.width * high / wide))
        }
        return TerminalSize(width: max(1, available.height * wide / high), height: available.height)
    }

    /// The largest frame, in pixels, worth asking the browser for when the pane has `cells`.
    public static func frameLimits(for cells: TerminalSize) -> TerminalSize {
        TerminalSize(
            width: min(max(cells.width * cellPixels.width, frameLimit.lowerBound), frameLimit.upperBound),
            height: min(max(cells.height * cellPixels.height, frameLimit.lowerBound), frameLimit.upperBound))
    }

    /// The viewport point under the middle of `cell`. Nil when the cell is outside the picture.
    public static func viewportPoint(
        cell: TerminalPoint, imageRect: TerminalRect, frame: PixelFrame
    ) -> ViewportPoint? {
        guard !imageRect.isEmpty, imageRect.contains(cell) else { return nil }
        let column = Double(cell.x - imageRect.minX) + 0.5
        let row = Double(cell.y - imageRect.minY) + 0.5
        return ViewportPoint(
            x: column * frame.viewportWidth / Double(imageRect.width),
            y: row * frame.viewportHeight / Double(imageRect.height))
    }

    /// What a mouse event over the picture asks of the page: a click for a left press, a wheel turn for
    /// a scroll, and nothing for releases, moves and drags.
    public static func intent(
        for event: MouseEvent, imageRect: TerminalRect, frame: PixelFrame
    ) -> BrowserTUIIntent? {
        guard let point = viewportPoint(cell: event.location, imageRect: imageRect, frame: frame) else {
            return nil
        }
        switch (event.kind, event.button) {
        case (.down, .left):
            return .pointerClick(x: point.x, y: point.y)
        case (.scroll, .wheelUp):
            return .pointerScroll(x: point.x, y: point.y, deltaY: -wheelNotch)
        case (.scroll, .wheelDown):
            return .pointerScroll(x: point.x, y: point.y, deltaY: wheelNotch)
        default:
            return nil
        }
    }

    /// FNV-1a over the image bytes: the identity the terminal caches an image under.
    public static func contentHash(_ bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in bytes {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}
