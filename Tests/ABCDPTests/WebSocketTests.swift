import ABCore
import Testing

@testable import ABCDP

/// The pure parts of the WebSocket client: digest, encoding, frame codec, handshake, and endpoints.
@Suite struct WebSocketCodecTests {
    private static let mask: [UInt8] = [0x37, 0xFA, 0x21, 0x3D]

    /// A server frame (unmasked) for the decoder to read.
    private static func serverFrame(_ opcode: WebSocketOpcode, _ payload: [UInt8], fin: Bool = true) -> [UInt8] {
        WebSocketFrameEncoder.encode(opcode, payload: payload, fin: fin, mask: nil)
    }

    private static func failure(_ body: () throws(ABError) -> Void) -> ABError? {
        do {
            try body()
            return nil
        } catch {
            return error
        }
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        var text = ""
        for byte in bytes {
            let digits = String(byte, radix: 16)
            text += digits.count == 1 ? "0" + digits : digits
        }
        return text
    }

    @Test func sha1AndBase64MatchPublishedVectors() {
        let hex = Self.hex
        #expect(hex(SHA1.digest([])) == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        #expect(hex(SHA1.digest(Array("abc".utf8))) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        let long = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
        #expect(hex(SHA1.digest(Array(long.utf8))) == "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
        #expect(Base64.encode([]).isEmpty)
        #expect(Base64.encode(Array("f".utf8)) == "Zg==")
        #expect(Base64.encode(Array("fo".utf8)) == "Zm8=")
        #expect(Base64.encode(Array("foobar".utf8)) == "Zm9vYmFy")
    }

    @Test func acceptValueMatchesRFC6455Example() {
        #expect(WebSocketHandshake.acceptValue(forKey: "dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
        #expect(WebSocketHandshake.makeKey().count == 24)
    }

    @Test func encoderUsesTheThreeLengthFormsAndMasks() {
        let small = WebSocketFrameEncoder.encode(.text, payload: Array("Hello".utf8), mask: Self.mask)
        // RFC 6455, section 5.7: a masked "Hello".
        #expect(small == [0x81, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58])
        let edge125 = WebSocketFrameEncoder.encode(.binary, payload: [UInt8](repeating: 1, count: 125), mask: nil)
        #expect(Array(edge125.prefix(2)) == [0x82, 125])
        let edge126 = WebSocketFrameEncoder.encode(.binary, payload: [UInt8](repeating: 1, count: 126), mask: nil)
        #expect(Array(edge126.prefix(4)) == [0x82, 126, 0x00, 126])
        let edge65535 = WebSocketFrameEncoder.encode(.binary, payload: [UInt8](repeating: 1, count: 65_535), mask: nil)
        #expect(Array(edge65535.prefix(4)) == [0x82, 126, 0xFF, 0xFF])
        let edge65536 = WebSocketFrameEncoder.encode(.binary, payload: [UInt8](repeating: 1, count: 65_536), mask: nil)
        #expect(Array(edge65536.prefix(10)) == [0x82, 127, 0, 0, 0, 0, 0, 1, 0, 0])
        let fragment = WebSocketFrameEncoder.encode(.text, payload: [], fin: false, mask: Self.mask)
        #expect(fragment == [0x01, 0x80] + Self.mask)
        #expect(WebSocketFrameEncoder.closePayload(code: 1000, reason: "bye") == [0x03, 0xE8] + Array("bye".utf8))
    }

    @Test(arguments: [0, 1, 125, 126, 65_535, 65_536, 200_000])
    func serverDecodesWhatAClientEncodesAtEveryLengthBoundary(length: Int) throws {
        let payload = (0..<length).map { UInt8(truncatingIfNeeded: $0) }
        let frame = WebSocketFrameEncoder.encode(.binary, payload: payload, mask: WebSocketFrameEncoder.randomMask())
        var decoder = WebSocketFrameDecoder(role: .server)
        // Byte by byte for short frames; in two halves for long ones.
        var messages: [WebSocketMessage] = []
        if frame.count < 300 {
            for byte in frame {
                messages += try decoder.append([byte])
            }
        } else {
            messages += try decoder.append(frame.prefix(frame.count / 2))
            #expect(messages.isEmpty)
            messages += try decoder.append(frame.dropFirst(frame.count / 2))
        }
        #expect(messages == [.binary(payload)])
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func fragmentsReassembleAroundInterleavedControlFrames() throws {
        var decoder = WebSocketFrameDecoder(role: .client)
        let stream =
            Self.serverFrame(.text, Array("Hel".utf8), fin: false)
            + Self.serverFrame(.ping, [1, 2])
            + Self.serverFrame(.continuation, Array("lo, ".utf8), fin: false)
            + Self.serverFrame(.pong, [])
            + Self.serverFrame(.continuation, Array("wörld".utf8))
            + Self.serverFrame(.close, WebSocketFrameEncoder.closePayload(code: 1001, reason: "going"))
            + Self.serverFrame(.close, [])
        let messages = try decoder.append(stream)
        #expect(
            messages == [
                .ping([1, 2]), .pong([]), .text(Array("Hello, wörld".utf8)),
                .close(code: 1001, reason: "going"), .close(code: nil, reason: "")
            ])
    }

    @Test func invalidFramesAreRejected() {
        struct Case {
            var role: WebSocketRole
            var bytes: [UInt8]
            var expected: String

            init(_ role: WebSocketRole, _ bytes: [UInt8], _ expected: String) {
                self.role = role
                self.bytes = bytes
                self.expected = expected
            }
        }
        let cases: [Case] = [
            Case(.client, [0x81 | 0x40, 0x00], "reserved bits"),
            Case(.client, [0x83, 0x00], "unknown opcode 3"),
            Case(.client, [0x81, 0x80, 0, 0, 0, 0], "a server frame is masked"),
            Case(.server, [0x81, 0x00], "a client frame is not masked"),
            Case(.client, [0x09, 0x00], "a control frame is fragmented"),
            Case(.client, [0x89, 126, 0x00, 126] + [UInt8](repeating: 0, count: 126), "longer than 125"),
            Case(.client, [0x82, 126, 0x00, 0x05], "a 16-bit length encodes 5"),
            Case(.client, [0x82, 127, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF], "a 64-bit length encodes 65535"),
            Case(.client, [0x82, 127, 0x80, 0, 0, 0, 0, 0, 0, 0], "most significant bit"),
            Case(.client, [0x80, 0x00], "a continuation frame has no message"),
            Case(.client, Self.serverFrame(.text, [1], fin: false) + Self.serverFrame(.text, [2]), "a new message"),
            Case(.client, Self.serverFrame(.text, [0xC3, 0x28]), "not valid UTF-8"),
            Case(.client, Self.serverFrame(.close, [0x03]), "close frame body has one byte"),
            Case(.client, Self.serverFrame(.close, [0x03, 0xE8, 0xFF]), "close reason is not valid UTF-8")
        ]
        for item in cases {
            var decoder = WebSocketFrameDecoder(role: item.role)
            let error = Self.failure { () throws(ABError) in _ = try decoder.append(item.bytes) }
            #expect(error?.code == .engineError, "\(item.expected)")
            let message = error?.message ?? "no error"
            #expect(message.contains(item.expected), "\(message) vs \(item.expected)")
        }
    }

    @Test func messagesOverTheLimitAreRejectedBeforeTheirPayloadArrives() {
        var single = WebSocketFrameDecoder(role: .client, maxMessageLength: 1000)
        let header: [UInt8] = [0x82, 126, 0x03, 0xE9]
        let tooLong = Self.failure { () throws(ABError) in _ = try single.append(header) }
        #expect(tooLong?.message.contains("exceeds 1000 bytes") == true)

        var fragmented = WebSocketFrameDecoder(role: .client, maxMessageLength: 1000)
        let first = Self.serverFrame(.binary, [UInt8](repeating: 0, count: 600), fin: false)
        let second = Self.serverFrame(.continuation, [UInt8](repeating: 0, count: 600))
        #expect(throws: Never.self) { _ = try fragmented.append(first) }
        let overflow = Self.failure { () throws(ABError) in _ = try fragmented.append(second.prefix(4)) }
        #expect(overflow?.message.contains("exceeds 1000 bytes") == true)

        let wire = WebSocketFrameDecoder(role: .client)
        #expect(wire.maxMessageLength == 64 * 1024 * 1024)
        var huge = WebSocketFrameDecoder(role: .client)
        let header64: [UInt8] = [0x82, 127, 0, 0, 0, 0, 0x04, 0, 0, 0x01]
        #expect(Self.failure { () throws(ABError) in _ = try huge.append(header64) }?.code == .engineError)
    }

    @Test func handshakeRequestAndResponseChecks() throws {
        let url = WebSocketURL(host: "::1", port: 9222, path: "/devtools/browser/abc")
        let request = try #require(String(validating: WebSocketHandshake.request(for: url, key: "k=="), as: UTF8.self))
        #expect(request.hasPrefix("GET /devtools/browser/abc HTTP/1.1\r\nHost: [::1]:9222\r\n"))
        #expect(request.contains("Sec-WebSocket-Key: k==\r\nSec-WebSocket-Version: 13\r\n\r\n"))
        #expect(!request.contains("Origin"))

        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        let good = Array(
            ("HTTP/1.1 101 Switching Protocols\r\nUpgrade: WebSocket\r\nConnection: keep-alive, Upgrade\r\n"
                + "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\nextra").utf8)
        let length = try #require(try WebSocketHandshake.responseHeadLength(in: good))
        #expect(length == good.count - 5)
        try WebSocketHandshake.verify(responseHead: Array(good[..<length]), key: key)
        #expect(try WebSocketHandshake.responseHeadLength(in: Array(good.prefix(20))) == nil)

        let refused = Array("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n".utf8)
        let refusal = Self.failure { () throws(ABError) in
            try WebSocketHandshake.verify(responseHead: refused, key: key)
        }
        #expect(refusal?.message.contains("HTTP 403") == true)
        let wrongAccept = Array(
            "HTTP/1.1 101 OK\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: x\r\n\r\n".utf8)
        let mismatch = Self.failure { () throws(ABError) in
            try WebSocketHandshake.verify(responseHead: wrongAccept, key: key)
        }
        #expect(mismatch?.message.contains("Sec-WebSocket-Accept") == true)
        let oversized = [UInt8](repeating: 0x41, count: WebSocketHandshake.maxHeadLength + 1)
        let overflow = Self.failure { () throws(ABError) in
            _ = try WebSocketHandshake.responseHeadLength(in: oversized)
        }
        #expect(overflow != nil)
    }

    @Test func endpointsParseToLoopbackTargets() throws {
        let browser = WebSocketURL(host: "127.0.0.1", port: 9222, path: "/devtools/browser/x-1")
        #expect(try DevToolsEndpoint.parse("ws://127.0.0.1:9222/devtools/browser/x-1") == .webSocket(browser))
        let local = WebSocketURL(host: "localhost", port: 9, path: "/")
        #expect(try DevToolsEndpoint.parse("WS://LOCALHOST:9/") == .webSocket(local))
        let ipv6 = WebSocketURL(host: "::1", port: 9222, path: "/")
        #expect(try DevToolsEndpoint.parse("ws://[::1]:9222") == .webSocket(ipv6))
        #expect(try DevToolsEndpoint.parse("127.0.0.1:9222") == .discovery(host: "127.0.0.1", port: 9222))
        #expect(try DevToolsEndpoint.parse("localhost:9222/") == .discovery(host: "localhost", port: 9222))
        #expect(try DevToolsEndpoint.parse("[::1]:9222") == .discovery(host: "::1", port: 9222))
        let discovery = DevToolsEndpoint.discovery(host: "localhost", port: 9222)
        #expect(try DevToolsEndpoint.parse("http://localhost:9222/json/version") == discovery)
        #expect(try DevToolsEndpoint.parse("9222") == .discovery(host: "127.0.0.1", port: 9222))
        #expect(browser.description == "ws://127.0.0.1:9222/devtools/browser/x-1")
    }

    @Test(arguments: [
        ("wss://127.0.0.1:9222/devtools/browser/x", "TLS DevTools endpoints"),
        ("https://localhost:9222", "TLS DevTools endpoints"),
        ("ws://example.com:9222/x", "must be on this machine"),
        ("ws://10.0.0.1:9222/x", "must be on this machine"),
        ("192.168.0.2:9222", "must be on this machine"),
        ("ws://user@127.0.0.1:9222/x", "credentials"),
        ("127.0.0.1", "needs a port"),
        ("127.0.0.1:0", "port must be"),
        ("127.0.0.1:70000", "port must be"),
        ("127.0.0.1:9222/devtools", "no path"),
        ("ftp://127.0.0.1:21", "unsupported scheme"),
        ("ws://[::1:9222/x", "missing its ]"),
        ("ws://127.0.0.1:9222/x#frag", "no fragment"),
        ("ws://127.0.0.1:9222/a b", "printable ASCII"),
        ("", "1 to 2048")
    ])
    func endpointsOutsideTheRulesAreRefused(text: String, expected: String) {
        let error = Self.failure { () throws(ABError) in _ = try DevToolsEndpoint.parse(text) }
        #expect(error?.code == .invalidArguments)
        #expect(error?.message.contains(expected) == true, "\(error?.message ?? "accepted") vs \(expected)")
        #expect(error?.hint != nil)
    }

    @Test func versionBodiesNameALoopbackWebSocket() throws {
        let body = Array(#"{"Browser":"Chrome/1","webSocketDebuggerUrl":"ws://127.0.0.1:1/devtools/browser/z"}"#.utf8)
        #expect(
            try DevToolsEndpointResolver.webSocketURL(fromVersionBody: body)
                == WebSocketURL(host: "127.0.0.1", port: 1, path: "/devtools/browser/z"))
        let remote = Array(#"{"webSocketDebuggerUrl":"ws://203.0.113.9:1/devtools/browser/z"}"#.utf8)
        #expect(throws: ABError.self) { try DevToolsEndpointResolver.webSocketURL(fromVersionBody: remote) }
        #expect(throws: ABError.self) { try DevToolsEndpointResolver.webSocketURL(fromVersionBody: Array("{}".utf8)) }
    }
}
