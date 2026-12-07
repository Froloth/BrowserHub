public import ABCore

/// Frame opcodes of RFC 6455, section 5.2.
public enum WebSocketOpcode: UInt8, Sendable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA

    /// Close, ping and pong. They may arrive between the fragments of a data message.
    public var isControl: Bool { rawValue & 0x8 != 0 }
}

/// Which end of the connection a codec works for. A client masks what it sends and expects unmasked
/// frames; a server does the opposite (RFC 6455, section 5.1).
public enum WebSocketRole: Sendable {
    case client
    case server
}

/// One complete message: a whole data message after reassembly, or one control frame.
public enum WebSocketMessage: Sendable, Equatable {
    /// UTF-8 text, already validated.
    case text([UInt8])
    case binary([UInt8])
    case ping([UInt8])
    case pong([UInt8])
    /// `code` is nil when the close frame carried no body.
    case close(code: UInt16?, reason: String)
}

/// Builds single frames. Pure.
public enum WebSocketFrameEncoder {
    /// The normal close status code.
    public static let normalClosure: UInt16 = 1000

    /// Encodes one frame. A client passes a 4-byte `mask`, which every client frame must carry;
    /// a server passes nil.
    public static func encode(
        _ opcode: WebSocketOpcode,
        payload: [UInt8],
        fin: Bool = true,
        mask: [UInt8]?
    ) -> [UInt8] {
        precondition(mask == nil || mask?.count == 4, "a WebSocket masking key has 4 bytes")
        var frame: [UInt8] = []
        frame.reserveCapacity(payload.count + 14)
        frame.append((fin ? 0x80 : 0) | opcode.rawValue)
        let maskBit: UInt8 = mask == nil ? 0 : 0x80
        switch payload.count {
        case 0...125:
            frame.append(maskBit | UInt8(payload.count))
        case 126...0xFFFF:
            frame.append(maskBit | 126)
            appendBigEndian(UInt64(payload.count), byteCount: 2, to: &frame)
        default:
            frame.append(maskBit | 127)
            appendBigEndian(UInt64(payload.count), byteCount: 8, to: &frame)
        }
        guard let mask else {
            frame.append(contentsOf: payload)
            return frame
        }
        frame.append(contentsOf: mask)
        for (index, byte) in payload.enumerated() {
            frame.append(byte ^ mask[index & 3])
        }
        return frame
    }

    /// The body of a close frame: the status code, then a UTF-8 reason cut to fit a control frame.
    public static func closePayload(code: UInt16, reason: String = "") -> [UInt8] {
        var payload: [UInt8] = []
        appendBigEndian(UInt64(code), byteCount: 2, to: &payload)
        payload.append(contentsOf: Array(reason.utf8).prefix(123))
        return payload
    }

    /// A fresh random masking key.
    public static func randomMask() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        let value = generator.next() as UInt32
        return [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
    }

    private static func appendBigEndian(_ value: UInt64, byteCount: Int, to bytes: inout [UInt8]) {
        for index in stride(from: byteCount - 1, through: 0, by: -1) {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
        }
    }
}

/// Cuts a byte stream into WebSocket messages: reassembles fragments, unmasks, and rejects anything
/// RFC 6455 forbids. Pure: feed it bytes in any chunking.
///
/// After an error the decoder must not be used again: the connection has to be failed.
public struct WebSocketFrameDecoder: Sendable {
    /// The largest message accepted, whole or reassembled: 64 MiB.
    public static let defaultMaxMessageLength = 64 * 1024 * 1024

    struct Header {
        var fin: Bool
        var opcode: WebSocketOpcode
        var maskOffset: Int?
        var payloadOffset: Int
        var payloadLength: Int
    }

    public let role: WebSocketRole
    public let maxMessageLength: Int

    private var buffer: [UInt8] = []
    private var fragments: [UInt8] = []
    private var fragmentOpcode: WebSocketOpcode?

    public init(role: WebSocketRole, maxMessageLength: Int = Self.defaultMaxMessageLength) {
        self.role = role
        self.maxMessageLength = maxMessageLength
    }

    /// Bytes received that do not yet form a whole frame.
    public var bufferedByteCount: Int { buffer.count }

    /// Appends bytes and returns every message they complete.
    public mutating func append(_ bytes: some Sequence<UInt8>) throws(ABError) -> [WebSocketMessage] {
        buffer.append(contentsOf: bytes)
        var messages: [WebSocketMessage] = []
        var offset = 0
        while let header = try readHeader(at: offset) {
            let end = header.payloadOffset + header.payloadLength
            guard end <= buffer.count else { break }
            var payload = Array(buffer[header.payloadOffset..<end])
            if let maskOffset = header.maskOffset {
                let mask = Array(buffer[maskOffset..<maskOffset + 4])
                for index in payload.indices {
                    payload[index] ^= mask[index & 3]
                }
            }
            offset = end
            if let message = try assemble(header, payload: payload) {
                messages.append(message)
            }
        }
        if offset > 0 {
            buffer.removeFirst(offset)
        }
        return messages
    }

    /// Reads the frame header at `offset`. Nil when it is not complete yet.
    private func readHeader(at offset: Int) throws(ABError) -> Header? {
        guard buffer.count - offset >= 2 else { return nil }
        let first = buffer[offset]
        let second = buffer[offset + 1]
        guard first & 0x70 == 0 else { throw Self.invalid("reserved bits are set, but no extension was negotiated") }
        guard let opcode = WebSocketOpcode(rawValue: first & 0x0F) else {
            throw Self.invalid("unknown opcode \(first & 0x0F)")
        }
        let masked = second & 0x80 != 0
        guard masked == (role == .server) else {
            throw Self.invalid(role == .client ? "a server frame is masked" : "a client frame is not masked")
        }
        guard let (length, lengthBytes) = try payloadLength(code: second & 0x7F, at: offset + 2) else { return nil }
        let header = Header(
            fin: first & 0x80 != 0, opcode: opcode,
            maskOffset: masked ? offset + 2 + lengthBytes : nil,
            payloadOffset: offset + 2 + lengthBytes + (masked ? 4 : 0),
            payloadLength: length)
        try check(header)
        return header
    }

    /// Decodes the 7-, 16- or 64-bit payload length. Returns the length and how many extra bytes it used.
    private func payloadLength(code: UInt8, at offset: Int) throws(ABError) -> (Int, Int)? {
        switch code {
        case 126:
            guard buffer.count - offset >= 2 else { return nil }
            let length = Int(buffer[offset]) << 8 | Int(buffer[offset + 1])
            guard length >= 126 else { throw Self.invalid("a 16-bit length encodes \(length)") }
            return (length, 2)
        case 127:
            guard buffer.count - offset >= 8 else { return nil }
            let raw = buffer[offset..<offset + 8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard raw >> 63 == 0 else { throw Self.invalid("the most significant bit of a 64-bit length is set") }
            guard raw > 0xFFFF else { throw Self.invalid("a 64-bit length encodes \(raw)") }
            guard raw <= UInt64(maxMessageLength) else { throw tooLarge() }
            return (Int(raw), 8)
        default:
            return (Int(code), 0)
        }
    }

    private func check(_ header: Header) throws(ABError) {
        if header.opcode.isControl {
            guard header.fin else { throw Self.invalid("a control frame is fragmented") }
            guard header.payloadLength <= 125 else { throw Self.invalid("a control frame is longer than 125 bytes") }
            return
        }
        let total = header.opcode == .continuation ? fragments.count + header.payloadLength : header.payloadLength
        guard total <= maxMessageLength else { throw tooLarge() }
    }

    private mutating func assemble(_ header: Header, payload: [UInt8]) throws(ABError) -> WebSocketMessage? {
        switch header.opcode {
        case .ping:
            return .ping(payload)
        case .pong:
            return .pong(payload)
        case .close:
            return try Self.closeMessage(payload)
        case .text, .binary:
            guard fragmentOpcode == nil else { throw Self.invalid("a new message started inside a fragmented one") }
            if header.fin {
                return try Self.complete(header.opcode, payload)
            }
            fragmentOpcode = header.opcode
            fragments = payload
            return nil
        case .continuation:
            guard let opcode = fragmentOpcode else { throw Self.invalid("a continuation frame has no message") }
            fragments.append(contentsOf: payload)
            guard header.fin else { return nil }
            defer {
                fragments = []
                fragmentOpcode = nil
            }
            return try Self.complete(opcode, fragments)
        }
    }

    private static func complete(_ opcode: WebSocketOpcode, _ payload: [UInt8]) throws(ABError) -> WebSocketMessage {
        guard opcode == .text else { return .binary(payload) }
        guard String(validating: payload, as: UTF8.self) != nil else {
            throw invalid("a text message is not valid UTF-8")
        }
        return .text(payload)
    }

    private static func closeMessage(_ payload: [UInt8]) throws(ABError) -> WebSocketMessage {
        guard !payload.isEmpty else { return .close(code: nil, reason: "") }
        guard payload.count >= 2 else { throw invalid("a close frame body has one byte") }
        let code = UInt16(payload[0]) << 8 | UInt16(payload[1])
        guard let reason = String(validating: payload.dropFirst(2), as: UTF8.self) else {
            throw invalid("a close reason is not valid UTF-8")
        }
        return .close(code: code, reason: reason)
    }

    private func tooLarge() -> ABError {
        ABError(
            .engineError, "a WebSocket message from the browser exceeds \(maxMessageLength) bytes",
            details: ["limit": .number(Double(maxMessageLength))])
    }

    private static func invalid(_ reason: String) -> ABError {
        ABError(.engineError, "invalid WebSocket frame: \(reason)")
    }
}
