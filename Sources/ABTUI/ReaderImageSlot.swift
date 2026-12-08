public import TerminalUI

/// How the reader draws the images of a page: in a fixed slot with the best protocol the terminal has,
/// in a fixed slot with half blocks only, or as one line of alt text.
public enum ReaderImageMode: String, Sendable, Equatable, CaseIterable {
    case auto
    case halfBlock = "half-block"
    case off
}

/// One picture of the page, cropped from a viewport screenshot: its pixels for half blocks and the same
/// pixels as a Kitty image.
public struct ReaderImageAsset: Sendable {
    public var rgba: RGBAImage
    public var kitty: KittyImageData
    public var pixelWidth: Int
    public var pixelHeight: Int

    /// The asset of `rgba`, its Kitty image hashed once so comparing two assets never walks their bytes.
    public init(rgba: RGBAImage) {
        self.rgba = rgba
        self.kitty = KittyImageData(
            contentHash: PixelGeometry.contentHash(rgba.rgba), bytes: rgba.rgba, format: .rgba32,
            pixelSize: rgba.pixelSize)
        self.pixelWidth = rgba.pixelSize.width
        self.pixelHeight = rgba.pixelSize.height
    }
}

extension ReaderImageAsset: Equatable {
    /// The hash and the size stand in for the bytes.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kitty.contentHash == rhs.kitty.contentHash && lhs.kitty.bytes.count == rhs.kitty.bytes.count
            && lhs.pixelWidth == rhs.pixelWidth && lhs.pixelHeight == rhs.pixelHeight
    }
}

/// Where the picture of one reader image slot is.
public enum ReaderImageLoadState: Sendable, Equatable {
    case pending
    case ready(ReaderImageAsset)
    case failed(String)
}

/// The fixed height of an inline image: one header line and a stage of seven. Every state of the slot
/// takes exactly these lines, so the text below never moves while a picture loads or fails.
public enum ReaderImageSlot {
    public static let reservedRows = 8
    public static let stageRows = 7
    /// Widest picture kept, in pixels: enough for a terminal stage, small enough to draw fast.
    public static let maximumPixelWidth = 320
}

/// The image of one reader block: its number among the images of the page, in document order, and its
/// alt text.
public struct ReaderImageSlotRef: Sendable, Equatable {
    public var index: Int
    public var alt: String
    public var reservedRows: Int

    public init(index: Int, alt: String, reservedRows: Int = ReaderImageSlot.reservedRows) {
        self.index = index
        self.alt = alt
        self.reservedRows = reservedRows
    }
}

/// Where an `<img>` of the page is in the viewport, in CSS pixels, as `page.eval` reports it.
public struct DOMImageRect: Sendable, Equatable, Codable {
    /// The number of the image among the visible-sized `<img>` elements of the page, in document order.
    public var index: Int
    public var alt: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var viewportWidth: Double
    public var viewportHeight: Double

    public init(
        index: Int, alt: String, x: Double, y: Double, width: Double, height: Double, viewportWidth: Double,
        viewportHeight: Double
    ) {
        self.index = index
        self.alt = alt
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
    }
}

/// Cuts the pictures of reader images out of a viewport screenshot. Pure arithmetic on pixels.
public enum ReaderImageCropper {
    /// The pixels of `rect` in `screenshot`, scaled from CSS pixels by the screenshot's device pixel
    /// ratio, clamped to the screenshot, and shrunk to `ReaderImageSlot.maximumPixelWidth`. Nil when less
    /// than two by two pixels of the image are inside the screenshot.
    public static func crop(_ screenshot: RGBAImage, rect: DOMImageRect) -> ReaderImageAsset? {
        guard rect.viewportWidth > 0, rect.viewportHeight > 0, rect.x.isFinite, rect.y.isFinite,
              rect.width.isFinite, rect.height.isFinite
        else { return nil }
        let size = screenshot.pixelSize
        let scaleX = Double(size.width) / rect.viewportWidth
        let scaleY = Double(size.height) / rect.viewportHeight
        let left = clamp((rect.x * scaleX).rounded(.down), to: size.width)
        let top = clamp((rect.y * scaleY).rounded(.down), to: size.height)
        let right = clamp(((rect.x + rect.width) * scaleX).rounded(.up), to: size.width)
        let bottom = clamp(((rect.y + rect.height) * scaleY).rounded(.up), to: size.height)
        guard right - left >= 2, bottom - top >= 2 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity((right - left) * (bottom - top) * 4)
        for row in top..<bottom {
            let start = (row * size.width + left) * 4
            bytes += screenshot.rgba[start..<(start + (right - left) * 4)]
        }
        guard let cropped = RGBAImage(pixelSize: TerminalSize(width: right - left, height: bottom - top), rgba: bytes)
        else { return nil }
        return ReaderImageAsset(rgba: shrunk(cropped))
    }

    /// `image` no wider than `ReaderImageSlot.maximumPixelWidth`, its shape kept.
    static func shrunk(_ image: RGBAImage) -> RGBAImage {
        let size = image.pixelSize
        guard size.width > ReaderImageSlot.maximumPixelWidth else { return image }
        let height = max(1, size.height * ReaderImageSlot.maximumPixelWidth / size.width)
        return image.sampled(width: ReaderImageSlot.maximumPixelWidth, height: height)
    }

    private static func clamp(_ value: Double, to limit: Int) -> Int {
        Int(min(max(0, value), Double(limit)))
    }

    /// Pairs each slot with the rect of its image: the first unused rect with the same alt text, or else
    /// the rect with the same number. Slots without a rect are left out.
    public static func match(_ slots: [ReaderImageSlotRef], rects: [DOMImageRect]) -> [Int: DOMImageRect] {
        var used = Set<Int>()
        var matched: [Int: DOMImageRect] = [:]
        for slot in slots {
            let byAlt = slot.alt.isEmpty ? nil : rects.first { !used.contains($0.index) && $0.alt == slot.alt }
            let byIndex = rects.first { !used.contains($0.index) && $0.index == slot.index }
            guard let rect = byAlt ?? byIndex else { continue }
            used.insert(rect.index)
            matched[slot.index] = rect
        }
        return matched
    }

    /// The state each slot ends in after one screenshot: its picture, `outside viewport` when its image is
    /// on the page but not in the screenshot (or there is no screenshot), or `image unavailable` when the
    /// page has no such image.
    public static func results(
        for slots: [ReaderImageSlotRef], rects: [DOMImageRect], screenshot: RGBAImage?
    ) -> [Int: ReaderImageLoadState] {
        let matched = match(slots, rects: rects)
        var results: [Int: ReaderImageLoadState] = [:]
        for slot in slots {
            guard let rect = matched[slot.index] else {
                results[slot.index] = .failed("image unavailable")
                continue
            }
            if let screenshot, let asset = crop(screenshot, rect: rect) {
                results[slot.index] = .ready(asset)
            } else {
                results[slot.index] = .failed("outside viewport")
            }
        }
        return results
    }
}
