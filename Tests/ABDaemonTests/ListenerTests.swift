import ABTransport
import Foundation
import NIOCore
import NIOPosix
import Testing

struct ListenerTests {
    /// On Darwin, NIO sometimes fails to set up a socket it has just accepted, for example when the
    /// client has already closed it. NIO drops that socket, keeps listening, and passes the error on.
    /// The listener must still hand over the next connection instead of ending, and the daemon with it.
    @Test func aConnectionThatFailsAsItIsAcceptedLeavesTheListenerOpen() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-listen-\(UUID().uuidString.prefix(8)).sock").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let framing = Framing.ndjson(maxFrameLength: 1024)
        let server = try await FramedChannels.listen(group: group, unixDomainSocketPath: path, framing: framing)
        // What NIO passes on when `fcntl` fails on an accepted socket (apple/swift-nio#1030). Its
        // initializer is internal; the error is an empty struct, so it is made from an empty value. It
        // runs on the listener's event loop before the connection below is accepted.
        try #require(MemoryLayout<NIOFcntlFailedError>.size == 0)
        let fcntlFailed = unsafeBitCast((), to: NIOFcntlFailedError.self)
        server.channel.pipeline.fireErrorCaught(fcntlFailed)
        let accepted = try await server.executeThenClose { clients in
            let client = try await FramedChannels.connect(group: group, unixDomainSocketPath: path, framing: framing)
            var iterator = clients.makeAsyncIterator()
            let outcome: Result<Bool, any Error>
            do {
                let next = try await iterator.next()
                try await next?.executeThenClose { _, _ in }
                outcome = .success(next != nil)
            } catch {
                outcome = .failure(error)
            }
            // Closed on every path: a channel dropped while open stops the test process.
            try await client.executeThenClose { _, _ in }
            return try outcome.get()
        }
        #expect(accepted)
        try await group.shutdownGracefully()
    }
}
