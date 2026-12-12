/// Incremental splitter for delimiter-terminated frames.
///
/// Used for NDJSON on the daemon socket (`\n`) and for the CDP pipe (`\0`).
/// The framer is a pure value: feed it bytes in any chunking and it returns
/// the complete frames seen so far, without their delimiter.
public struct DelimitedFramer: Sendable {
    public enum FramingError: Error, Equatable, Sendable {
        /// A frame grew past `maxFrameLength` before its delimiter arrived.
        case frameTooLarge(limit: Int)
    }

    public static let newline: UInt8 = 0x0A
    public static let nul: UInt8 = 0x00

    public let delimiter: UInt8
    public let maxFrameLength: Int

    private var pending: [UInt8] = []
    /// Bytes of `pending` already known to contain no delimiter.
    private var scanned = 0

    public init(delimiter: UInt8, maxFrameLength: Int) {
        precondition(maxFrameLength > 0, "maxFrameLength must be positive")
        self.delimiter = delimiter
        self.maxFrameLength = maxFrameLength
    }

    /// Number of buffered bytes that do not yet form a complete frame.
    public var bufferedByteCount: Int { pending.count }

    /// Appends bytes and returns every frame completed by them.
    ///
    /// After an error the framer must not be used again: the stream position is lost.
    public mutating func append(_ bytes: some Sequence<UInt8>) throws(FramingError) -> [[UInt8]] {
        pending.append(contentsOf: bytes)
        var frames: [[UInt8]] = []
        var frameStart = 0
        var index = scanned
        while index < pending.count {
            if pending[index] == delimiter {
                guard index - frameStart <= maxFrameLength else {
                    throw .frameTooLarge(limit: maxFrameLength)
                }
                frames.append(Array(pending[frameStart..<index]))
                frameStart = index + 1
            }
            index += 1
        }
        if frameStart > 0 {
            pending.removeFirst(frameStart)
        }
        scanned = pending.count
        guard pending.count <= maxFrameLength else {
            throw .frameTooLarge(limit: maxFrameLength)
        }
        return frames
    }
}
