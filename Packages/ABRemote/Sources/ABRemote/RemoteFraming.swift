public import Foundation

public enum RemoteFrameError: Error, Equatable, Sendable {
    case frameTooLarge(length: Int, limit: Int)
}

/// Length-prefixed frames over a byte stream: a 4-byte big-endian length, then the payload.
///
/// The parser only holds bytes, so the Mac and the phone feed it from their own `NWConnection` reads.
public struct RemoteFrameCodec: Sendable {
    /// 8 MiB: room for a JPEG frame as base64 JSON, small enough to refuse a hostile length early.
    public static let maxFrameLength = 8 * 1024 * 1024
    private static let headerLength = 4

    private var buffer = Data()

    public init() {}

    /// The bytes received and not yet returned as a frame.
    public var bufferedByteCount: Int { buffer.count }

    /// The bytes to send for one payload.
    public static func frame(_ payload: Data) throws -> Data {
        guard payload.count <= maxFrameLength else {
            throw RemoteFrameError.frameTooLarge(length: payload.count, limit: maxFrameLength)
        }
        var framed = UInt32(payload.count).bigEndianData
        framed.append(payload)
        return framed
    }

    public mutating func append(_ data: Data) {
        buffer.append(data)
    }

    /// The next complete payload, or `nil` when more bytes are needed.
    ///
    /// An oversized length is thrown before the payload arrives and on every later call: the stream cannot be
    /// resynchronized, so the caller closes the connection.
    public mutating func nextFrame() throws -> Data? {
        guard buffer.count >= Self.headerLength else { return nil }
        let length = buffer.prefix(Self.headerLength).reduce(0) { $0 << 8 | Int($1) }
        guard length <= Self.maxFrameLength else {
            throw RemoteFrameError.frameTooLarge(length: length, limit: Self.maxFrameLength)
        }
        guard buffer.count >= Self.headerLength + length else { return nil }
        let payload = Data(buffer.dropFirst(Self.headerLength).prefix(length))
        buffer = Data(buffer.dropFirst(Self.headerLength + length))
        return payload
    }
}

extension FixedWidthInteger {
    /// The value as big-endian bytes.
    var bigEndianData: Data {
        withUnsafeBytes(of: bigEndian) { Data($0) }
    }
}
