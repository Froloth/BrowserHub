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

/// One screencast frame, ready for the Kitty graphics protocol, and for half blocks once its pixels
/// are decoded.
public struct PixelFrame: Sendable {
    public var sequence: Int
    public var image: KittyImageData
    /// The page viewport the picture shows, in CSS pixels.
    public var viewportWidth: Double
    public var viewportHeight: Double
    /// The decoded pixels, for half blocks. Nil until asked for, or when the bytes are no PNG it reads.
    public var rgba: RGBAImage?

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

    /// True when both frames show the same picture of the same viewport.
    public func showsSamePicture(as other: Self) -> Bool {
        sequence == other.sequence && image.contentHash == other.image.contentHash
            && image.bytes.count == other.image.bytes.count && image.pixelSize == other.image.pixelSize
            && viewportWidth == other.viewportWidth && viewportHeight == other.viewportHeight
    }

    /// Decodes the PNG bytes into `rgba` for half blocks.
    public mutating func decodePixels() {
        rgba = PNGDecoder.decodeRGBA(image.bytes)
    }
}

extension PixelFrame: Equatable {
    /// Frames are the same when they show the same bytes of the same viewport and both have, or both
    /// lack, decoded pixels. The hash and the length stand in for the bytes, so comparing two frames does
    /// not walk two images.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.showsSamePicture(as: rhs) && (lhs.rgba == nil) == (rhs.rgba == nil)
    }
}

/// The arithmetic of the pixel view: how large the picture is in cells, and which point of the page a
/// cell stands for.
public enum PixelGeometry {
    /// Pixels assumed per terminal cell. A cell is twice as high as it is wide.
    public static let cellPixels = TerminalSize(width: 10, height: 20)
    /// Pixels worth asking for per cell drawn with half blocks: twice the two the cell shows.
    public static let halfBlockCellPixels = TerminalSize(width: 2, height: 4)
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
    public static func frameLimits(
        for cells: TerminalSize, graphics: TerminalGraphicsProtocol = .kitty
    ) -> TerminalSize {
        let perCell = graphics == .kitty ? cellPixels : halfBlockCellPixels
        return TerminalSize(
            width: min(max(cells.width * perCell.width, frameLimit.lowerBound), frameLimit.upperBound),
            height: min(max(cells.height * perCell.height, frameLimit.lowerBound), frameLimit.upperBound))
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

    /// The viewport point under the cell of the picture nearest to `cell`. A pointer that leaves the
    /// picture while its button is held stays at the edge it crossed. Nil when there is no picture.
    public static func clampedViewportPoint(
        cell: TerminalPoint, imageRect: TerminalRect, frame: PixelFrame
    ) -> ViewportPoint? {
        guard !imageRect.isEmpty else { return nil }
        let inside = TerminalPoint(
            x: min(max(cell.x, imageRect.minX), imageRect.maxX - 1),
            y: min(max(cell.y, imageRect.minY), imageRect.maxY - 1))
        return viewportPoint(cell: inside, imageRect: imageRect, frame: frame)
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
