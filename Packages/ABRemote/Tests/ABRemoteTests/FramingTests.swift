import ABRemote
import Foundation
import Testing

@Suite("Frame codec")
struct FramingTests {
    @Test func framesWithABigEndianLength() throws {
        let framed = try RemoteFrameCodec.frame(Data(repeating: 0xAB, count: 258))
        #expect(Array(framed.prefix(4)) == [0, 0, 1, 2])
        #expect(framed.count == 262)
    }

    @Test func reassemblesAFrameThatArrivesByteByByte() throws {
        let payload = Data("pointerMove".utf8)
        var codec = RemoteFrameCodec()
        let framed = try RemoteFrameCodec.frame(payload)

        for byte in framed.dropLast() {
            codec.append(Data([byte]))
            #expect(try codec.nextFrame() == nil)
        }
        codec.append(framed.suffix(1))
        #expect(try codec.nextFrame() == payload)
        #expect(try codec.nextFrame() == nil)
        #expect(codec.bufferedByteCount == 0)
    }

    @Test func splitsSeveralFramesFromOneRead() throws {
        let payloads = [Data("one".utf8), Data(), Data(repeating: 0x7F, count: 70_000), Data("four".utf8)]
        var stream = Data()
        for payload in payloads {
            stream.append(try RemoteFrameCodec.frame(payload))
        }
        var codec = RemoteFrameCodec()
        // The last frame is cut inside its header.
        codec.append(stream.dropLast(6))

        var received: [Data] = []
        while let frame = try codec.nextFrame() {
            received.append(frame)
        }
        #expect(received == Array(payloads.dropLast()))
        #expect(codec.bufferedByteCount == 2)

        codec.append(stream.suffix(6))
        #expect(try codec.nextFrame() == payloads.last)
        #expect(try codec.nextFrame() == nil)
    }

    @Test func acceptsAFrameOfExactlyTheLimit() throws {
        let payload = Data(repeating: 0x11, count: RemoteFrameCodec.maxFrameLength)
        var codec = RemoteFrameCodec()
        codec.append(try RemoteFrameCodec.frame(payload))
        #expect(try codec.nextFrame() == payload)
    }

    @Test func rejectsAnOversizedLengthBeforeThePayloadArrives() throws {
        let limit = RemoteFrameCodec.maxFrameLength
        var codec = RemoteFrameCodec()
        // 0x00800001 is one byte over 8 MiB.
        codec.append(Data([0x00, 0x80, 0x00, 0x01]))

        #expect(throws: RemoteFrameError.frameTooLarge(length: limit + 1, limit: limit)) { try codec.nextFrame() }
        // The stream cannot recover, so the error stays.
        codec.append(Data(repeating: 0, count: 64))
        #expect(throws: RemoteFrameError.frameTooLarge(length: limit + 1, limit: limit)) { try codec.nextFrame() }
    }

    @Test func rejectsTheLargestPossibleLength() {
        var codec = RemoteFrameCodec()
        codec.append(Data([0xFF, 0xFF, 0xFF, 0xFF]))
        #expect(throws: RemoteFrameError.self) { try codec.nextFrame() }
    }

    @Test func refusesToFrameAnOversizedPayload() {
        let limit = RemoteFrameCodec.maxFrameLength
        #expect(throws: RemoteFrameError.frameTooLarge(length: limit + 1, limit: limit)) {
            try RemoteFrameCodec.frame(Data(count: limit + 1))
        }
    }

    @Test func carriesSealedMessagesEndToEnd() throws {
        let envelope = RemoteClientEnvelope(seq: 7, message: .insertText("안녕하세요"))
        let payload = try RemoteWireCoder.encode(envelope)
        var codec = RemoteFrameCodec()
        codec.append(try RemoteFrameCodec.frame(payload))

        let frame = try #require(try codec.nextFrame())
        #expect(try RemoteWireCoder.decode(RemoteClientEnvelope.self, from: frame) == envelope)
    }
}
