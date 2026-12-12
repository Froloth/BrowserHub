internal import ABCDP
public import ABCore
internal import Foundation

/// The size of an image in pixels.
public struct PixelSize: Sendable, Equatable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// Reads the size of a PNG from its `IHDR` chunk, without decoding the image.
public enum PNGHeader {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    static let headerChunkType: [UInt8] = Array("IHDR".utf8)
    /// Signature, chunk length, chunk type, width and height.
    static let prefixLength = 24

    /// The pixel size, or nil when `bytes` do not start like a PNG or name an empty image.
    public static func pixelSize(of bytes: [UInt8]) -> PixelSize? {
        guard bytes.count >= prefixLength, Array(bytes[0..<8]) == signature,
            Array(bytes[12..<16]) == headerChunkType
        else { return nil }
        let width = bigEndian(bytes[16..<20])
        let height = bigEndian(bytes[20..<24])
        // PNG allows up to 2^31 - 1 per side; a zero side is not an image.
        guard (1...Int(Int32.max)).contains(width), (1...Int(Int32.max)).contains(height) else { return nil }
        return PixelSize(width: width, height: height)
    }

    private static func bigEndian(_ bytes: ArraySlice<UInt8>) -> Int {
        bytes.reduce(0) { $0 << 8 | Int($1) }
    }
}

/// One picture of a tab from `Page.startScreencast`.
public struct ScreencastFrame: Sendable, Equatable {
    /// Counts the frames since the stream started, from 1.
    public var sequence: Int
    public var png: [UInt8]
    public var pixelSize: PixelSize
    /// The page viewport in CSS pixels. Pointer coordinates of `viewportClick` are in this space.
    public var viewportWidth: Double
    public var viewportHeight: Double

    /// The image as base64, the form it crosses the daemon socket in.
    public var base64: String {
        Data(png).base64EncodedString()
    }
}

/// Whether a tab streams frames, and the newest one.
public struct ScreencastStatus: Sendable, Equatable {
    public var tab: TabID
    public var active: Bool
    public var sequence: Int
    public var frame: ScreencastFrame?
}

/// What a page remembers of its screencast. Only the newest frame is kept.
struct ScreencastState {
    var active = false
    var sequence = 0
    var frame: ScreencastFrame?
}

/// How frames are asked for. Nil limits leave the size to the browser.
public struct ScreencastOptions: Sendable, Equatable {
    public var maxWidth: Int?
    public var maxHeight: Int?
    public var quality: Int?

    public init(maxWidth: Int? = nil, maxHeight: Int? = nil, quality: Int? = nil) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.quality = quality
    }
}

/// The pixel view of a tab: `Page.startScreencast`, its frames, and `Page.stopScreencast`.
///
/// A frame can show anything the page shows. It stays in memory, is handed only to the caller that
/// asks for it, and is never written to a log or an event.
extension BrowserPage {
    /// How long `startScreencast` waits for the first frame before it answers without one.
    static let firstFrameWait: Duration = .seconds(2)

    /// Starts streaming PNG frames, or restarts the stream with new limits, and waits briefly for the
    /// first frame.
    public func startScreencast(
        _ options: ScreencastOptions = ScreencastOptions()
    ) async throws(ABError) -> ScreencastStatus {
        try await ensureAttached()
        if screencast.active {
            _ = try await send("Page.stopScreencast", sessionID: mainSessionID)
        }
        screencast = ScreencastState(active: true)
        var params: [String: JSONValue] = ["format": "png", "everyNthFrame": 1]
        if let maxWidth = options.maxWidth { params["maxWidth"] = .number(Double(maxWidth)) }
        if let maxHeight = options.maxHeight { params["maxHeight"] = .number(Double(maxHeight)) }
        if let quality = options.quality { params["quality"] = .number(Double(quality)) }
        do throws(ABError) {
            _ = try await send("Page.startScreencast", params: .object(params), sessionID: mainSessionID)
        } catch {
            screencast = ScreencastState()
            throw error
        }
        await waitForScreencastFrame(after: 0, until: clock.now + Self.firstFrameWait)
        return screencastStatus()
    }

    /// Stops the stream. The last frame is forgotten. Stopping a stream that is not running does nothing.
    public func stopScreencast() async -> ScreencastStatus {
        if screencast.active, attached {
            // A page that is closing no longer answers; the stream ends with it.
            _ = try? await send("Page.stopScreencast", sessionID: mainSessionID)
        }
        screencast = ScreencastState()
        return screencastStatus()
    }

    /// The stream state and the newest frame, without waiting.
    public func screencastStatus() -> ScreencastStatus {
        ScreencastStatus(
            tab: tabID, active: screencast.active, sequence: screencast.sequence, frame: screencast.frame)
    }

    /// Waits until a frame newer than `sequence` arrived, the stream stopped, or `deadline` passed.
    func waitForScreencastFrame(after sequence: Int, until deadline: ContinuousClock.Instant) async {
        while screencast.active, screencast.sequence <= sequence, clock.now < deadline, !Task.isCancelled {
            await waitNextEvent(until: deadline)
        }
    }

    /// Keeps a `Page.screencastFrame` of the main frame and acknowledges it at once, so the browser
    /// sends the next one. A frame that is not a PNG is acknowledged and dropped.
    func handleScreencastFrame(_ event: CDPEvent) {
        guard event.sessionId == mainSessionID, let ackID = event.params["sessionId"]?.intValue else { return }
        // The acknowledgement is answered by the browser and must not wait for anything else here.
        Task { [connection, mainSessionID] in
            _ = try? await connection.send(
                "Page.screencastFrameAck", params: ["sessionId": .number(Double(ackID))], sessionID: mainSessionID)
        }
        guard screencast.active, let encoded = event.params["data"]?.stringValue,
            let data = Data(base64Encoded: encoded)
        else { return }
        let png = [UInt8](data)
        guard let pixelSize = PNGHeader.pixelSize(of: png) else { return }
        let metadata = event.params["metadata"]
        screencast.sequence += 1
        screencast.frame = ScreencastFrame(
            sequence: screencast.sequence,
            png: png,
            pixelSize: pixelSize,
            viewportWidth: Self.positive(metadata?["deviceWidth"]) ?? Double(pixelSize.width),
            viewportHeight: Self.positive(metadata?["deviceHeight"]) ?? Double(pixelSize.height))
    }

    /// A finite number above zero, or nil.
    private static func positive(_ value: JSONValue?) -> Double? {
        guard case .number(let number) = value, number.isFinite, number > 0 else { return nil }
        return number
    }

    /// Forgets the stream of a page whose event listener stopped.
    func resetScreencast() {
        screencast = ScreencastState()
    }
}
