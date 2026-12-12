import ABCore
import Foundation
import Testing

@Suite struct DelimitedFramerTests {
    private static let stream = Array("{\"a\":1}\n\n{\"b\":[1,2]}\nfinal".utf8)

    @Test("frames are the same wherever the stream is cut", arguments: 0...stream.count)
    func splitAnywhere(cut: Int) throws {
        var framer = DelimitedFramer(delimiter: DelimitedFramer.newline, maxFrameLength: 64)
        var frames = try framer.append(Self.stream[..<cut])
        frames += try framer.append(Self.stream[cut...])
        #expect(frames.map { String(bytes: $0, encoding: .utf8) } == ["{\"a\":1}", "", "{\"b\":[1,2]}"])
        #expect(framer.bufferedByteCount == "final".utf8.count)
    }

    @Test func oneByteAtATime() throws {
        var framer = DelimitedFramer(delimiter: DelimitedFramer.nul, maxFrameLength: 8)
        var frames: [[UInt8]] = []
        for byte in [1, 2, 0, 3, 0, 0] as [UInt8] {
            frames += try framer.append([byte])
        }
        #expect(frames == [[1, 2], [3], []])
        #expect(framer.bufferedByteCount == 0)
    }

    @Test func frameAtTheLimitIsAccepted() throws {
        var framer = DelimitedFramer(delimiter: DelimitedFramer.newline, maxFrameLength: 3)
        #expect(try framer.append(Array("abc\n".utf8)) == [Array("abc".utf8)])
    }

    @Test func completeFrameOverTheLimitIsRejected() {
        var framer = DelimitedFramer(delimiter: DelimitedFramer.newline, maxFrameLength: 3)
        #expect(throws: DelimitedFramer.FramingError.frameTooLarge(limit: 3)) {
            try framer.append(Array("abcd\n".utf8))
        }
    }

    @Test func unterminatedFrameOverTheLimitIsRejected() throws {
        var framer = DelimitedFramer(delimiter: DelimitedFramer.newline, maxFrameLength: 3)
        #expect(try framer.append(Array("abc".utf8)).isEmpty)
        #expect(throws: DelimitedFramer.FramingError.frameTooLarge(limit: 3)) {
            try framer.append(Array("d".utf8))
        }
    }
}
