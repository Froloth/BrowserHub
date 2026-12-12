internal import ABCore
public import NIOCore
public import NIOPosix

/// A channel that carries whole frames in both directions.
public typealias FrameChannel = NIOAsyncChannel<[UInt8], [UInt8]>

/// How a byte stream is cut into frames.
public struct Framing: Sendable, Equatable {
    public var delimiter: UInt8
    public var maxFrameLength: Int

    public init(delimiter: UInt8, maxFrameLength: Int) {
        self.delimiter = delimiter
        self.maxFrameLength = maxFrameLength
    }

    /// One JSON document per line.
    public static func ndjson(maxFrameLength: Int) -> Self {
        Self(delimiter: DelimitedFramer.newline, maxFrameLength: maxFrameLength)
    }

    /// Chrome's `--remote-debugging-pipe` format: JSON documents separated by NUL.
    /// The limit is generous because screenshots and response bodies arrive base64-encoded in one message.
    public static let cdpPipe = Self(delimiter: DelimitedFramer.nul, maxFrameLength: 256 * 1024 * 1024)
}

/// Adapts the pure `DelimitedFramer` to a NIO pipeline. It contains no protocol logic.
final class DelimitedFrameHandler: ChannelDuplexHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = [UInt8]
    typealias OutboundIn = [UInt8]
    typealias OutboundOut = ByteBuffer

    private var framer: DelimitedFramer

    init(_ framing: Framing) {
        self.framer = DelimitedFramer(delimiter: framing.delimiter, maxFrameLength: framing.maxFrameLength)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        do {
            for frame in try framer.append(buffer.readableBytesView) {
                context.fireChannelRead(wrapInboundOut(frame))
            }
        } catch {
            context.fireErrorCaught(error)
            context.close(promise: nil)
        }
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let frame = unwrapOutboundIn(data)
        assert(!frame.contains(framer.delimiter), "frame payload must not contain the delimiter")
        var buffer = context.channel.allocator.buffer(capacity: frame.count + 1)
        buffer.writeBytes(frame)
        buffer.writeInteger(framer.delimiter)
        context.write(wrapOutboundOut(buffer), promise: promise)
    }
}

public enum FramedChannels {
    /// Wraps two pipe descriptors. NIO takes ownership and closes them with the channel.
    public static func pipe(
        group: MultiThreadedEventLoopGroup,
        input: CInt,
        output: CInt,
        framing: Framing
    ) async throws -> FrameChannel {
        try await NIOPipeBootstrap(group: group)
            .takingOwnershipOfDescriptors(input: input, output: output) { channel in
                channel.eventLoop.makeCompletedFuture { try wrap(channel, framing) }
            }
    }

    public static func connect(
        group: MultiThreadedEventLoopGroup,
        unixDomainSocketPath path: String,
        framing: Framing
    ) async throws -> FrameChannel {
        try await ClientBootstrap(group: group)
            .connect(unixDomainSocketPath: path) { channel in
                channel.eventLoop.makeCompletedFuture { try wrap(channel, framing) }
            }
    }

    /// Takes over a connected socket that another accept loop handed over, such as BrowserKit's daemon. NIO
    /// owns the descriptor from then on and closes it with the channel.
    public static func adopt(
        group: MultiThreadedEventLoopGroup,
        socket descriptor: CInt,
        framing: Framing
    ) async throws -> FrameChannel {
        try await ClientBootstrap(group: group)
            .withConnectedSocket(descriptor) { channel in
                channel.eventLoop.makeCompletedFuture { try wrap(channel, framing) }
            }
    }

    /// Binds a Unix domain socket, replacing a stale socket file at the same path.
    public static func listen(
        group: MultiThreadedEventLoopGroup,
        unixDomainSocketPath path: String,
        framing: Framing
    ) async throws -> NIOAsyncChannel<FrameChannel, Never> {
        try await ServerBootstrap(group: group)
            .serverChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(DroppedAcceptHandler())
                }
            }
            .bind(unixDomainSocketPath: path, cleanupExistingSocketFile: true) { channel in
                channel.eventLoop.makeCompletedFuture { try wrap(channel, framing) }
            }
    }

    private static func wrap(_ channel: any Channel, _ framing: Framing) throws -> FrameChannel {
        try channel.pipeline.syncOperations.addHandler(DelimitedFrameHandler(framing))
        return try FrameChannel(wrappingChannelSynchronously: channel)
    }
}

/// Keeps a listener open when one incoming connection fails while it is accepted. On Darwin, `fcntl`
/// on a socket that was just accepted sometimes fails with `EINVAL`, for example when the client has
/// already closed it (apple/swift-nio#1030). NIO then closes that one socket and keeps listening, but
/// still passes the error on. Passed on, it would end the stream of accepted connections, and with
/// it the daemon.
final class DroppedAcceptHandler: ChannelInboundHandler {
    typealias InboundIn = any Channel
    typealias InboundOut = any Channel

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        guard !(error is NIOFcntlFailedError) else { return }
        context.fireErrorCaught(error)
    }
}
