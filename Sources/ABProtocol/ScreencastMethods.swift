public import ABCore

/// What `page.screencast` does: start the stream of a tab, stop it, or read its latest frame.
public enum ScreencastAction: String, Sendable, Codable, CaseIterable {
    case start
    case stop
    case frame
}

/// Params of `page.screencast`. `maxWidth`, `maxHeight` and `quality` apply to `start` only.
public struct ScreencastParams: Sendable, Equatable, Codable {
    public static let dimensionRange = 16...4096
    public static let qualityRange = 1...100

    public var session: SessionID
    public var action: ScreencastAction
    public var tab: TabID?
    /// The browser scales frames down to fit this width in pixels.
    public var maxWidth: Int?
    /// The browser scales frames down to fit this height in pixels.
    public var maxHeight: Int?
    /// A compression hint from 1 to 100. Frames are PNG, so the browser may ignore it.
    public var quality: Int?

    public init(session: SessionID, action: ScreencastAction, tab: TabID? = nil) {
        self.session = session
        self.action = action
        self.tab = tab
    }

    /// Checks the ranges of the size and quality hints, and that only `start` carries them.
    @discardableResult
    public func validated() throws(ABError) -> Self {
        let hints = [("maxWidth", maxWidth), ("maxHeight", maxHeight), ("quality", quality)]
        for (name, value) in hints {
            guard let value else { continue }
            guard action == .start else {
                throw ABError(.invalidArguments, "the screencast action \(action.rawValue) takes no \(name)")
            }
            let range = name == "quality" ? Self.qualityRange : Self.dimensionRange
            guard range.contains(value) else {
                throw ABError(
                    .invalidArguments, "\(name) must be between \(range.lowerBound) and \(range.upperBound)")
            }
        }
        return self
    }
}

/// The state of a tab's screencast and, when there is one, its latest frame.
///
/// A frame is a picture of the page and can show anything the page shows, so it is returned only to the
/// client that asked and never logged or broadcast.
public struct ScreencastResult: Sendable, Equatable, Codable {
    public var tab: TabID
    /// True while the browser streams frames of the tab.
    public var active: Bool
    /// Counts the frames received since the stream started. Zero when there is no frame yet.
    public var sequence: Int
    /// The latest frame as base64 PNG. Nil when there is no frame yet.
    public var imageBase64: String?
    /// Size of the frame image in pixels, read from the PNG header.
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// Size of the page viewport the frame shows, in CSS pixels. Pointer coordinates are in this space.
    public var viewportWidth: Double?
    public var viewportHeight: Double?

    public init(tab: TabID, active: Bool, sequence: Int) {
        self.tab = tab
        self.active = active
        self.sequence = sequence
    }
}
