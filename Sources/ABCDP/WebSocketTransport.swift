public import ABCore
public import NIOCore
internal import NIOPosix

/// CDP over a WebSocket to a browser started elsewhere with `--remote-debugging-port`.
///
/// `connect` opens the TCP connection and completes the opening handshake, so a refused upgrade fails
/// there. `run` then carries one CDP message per text frame, answers pings, and stops on a close frame.
public struct WebSocketTransport: CDPTransport {
    private let channel: NIOAsyncChannel<ByteBuffer, ByteBuffer>
    public let url: WebSocketURL
    private let maxMessageLength: Int

    /// Connects to `url` and completes the WebSocket handshake.
    public static func connect(
        to url: WebSocketURL,
        group: any EventLoopGroup,
        maxMessageLength: Int = WebSocketFrameDecoder.defaultMaxMessageLength
    ) async throws(ABError) -> Self {
        let key = WebSocketHandshake.makeKey()
        let request = WebSocketHandshake.request(for: url, key: key)
        let connected: NIOAsyncChannel<ByteBuffer, ByteBuffer>
        let upgraded: EventLoopFuture<Void>
        do {
            (connected, upgraded) = try await ClientBootstrap(group: group)
                .connectTimeout(.seconds(10))
                .connect(host: url.host, port: url.port) { raw in
                    raw.eventLoop.makeCompletedFuture {
                        let promise = raw.eventLoop.makePromise(of: Void.self)
                        try raw.pipeline.syncOperations.addHandler(
                            WebSocketUpgradeHandler(request: request, key: key, promise: promise))
                        let wrapped = try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: raw)
                        return (wrapped, promise.futureResult)
                    }
                }
        } catch {
            throw ABError(
                .engineError, "cannot connect to the DevTools WebSocket at \(url.authority): \(error)",
                hint: "check that the browser still runs with --remote-debugging-port=\(url.port)", retryable: true)
        }
        do {
            try await withTaskCancellationHandler {
                try await upgraded.get()
            } onCancel: {
                connected.channel.close(promise: nil)
            }
        } catch {
            // Finishing the async channel before dropping it is NIO's contract.
            try? await connected.executeThenClose { _, _ in }
            throw error as? ABError
                ?? ABError(.engineError, "the WebSocket handshake with \(url.authority) failed: \(error)")
        }
        return Self(channel: connected, url: url, maxMessageLength: maxMessageLength)
    }

    private enum Finished: Sendable {
        case encoder
        case writer
        case reader
    }

    public func run(
        outbound: AsyncStream<[UInt8]>,
        onFrame: @escaping @Sendable ([UInt8]) async -> Void
    ) async throws {
        let limit = maxMessageLength
        try await channel.executeThenClose { inbound, writer in
            // Every frame goes through one queue, so a pong never lands inside another frame.
            let (frames, frameQueue) = AsyncStream<[UInt8]>.makeStream()
            try await withThrowingTaskGroup(of: Finished.self) { group in
                group.addTask {
                    for await message in outbound {
                        frameQueue.yield(Self.clientFrame(.text, message))
                    }
                    let goodbye = WebSocketFrameEncoder.closePayload(code: WebSocketFrameEncoder.normalClosure)
                    frameQueue.yield(Self.clientFrame(.close, goodbye))
                    frameQueue.finish()
                    return .encoder
                }
                group.addTask {
                    for await frame in frames {
                        try await writer.write(ByteBuffer(bytes: frame))
                    }
                    return .writer
                }
                group.addTask {
                    // Once the browser stops sending, only queued replies (a close echo) remain to write.
                    defer { frameQueue.finish() }
                    try await Self.read(inbound, limit: limit, replies: frameQueue, onFrame: onFrame)
                    return .reader
                }
                defer { group.cancelAll() }
                // Either side ending finishes the queue; the connection ends once the writer has drained it.
                while let finished = try await group.next(), finished != .writer {}
            }
        }
    }

    private static func read(
        _ inbound: NIOAsyncChannelInboundStream<ByteBuffer>,
        limit: Int,
        replies: AsyncStream<[UInt8]>.Continuation,
        onFrame: @Sendable ([UInt8]) async -> Void
    ) async throws {
        var decoder = WebSocketFrameDecoder(role: .client, maxMessageLength: limit)
        for try await buffer in inbound {
            for message in try decoder.append(buffer.readableBytesView) {
                switch message {
                case .text(let payload), .binary(let payload):
                    await onFrame(payload)
                case .ping(let payload):
                    replies.yield(clientFrame(.pong, payload))
                case .pong:
                    continue
                case .close(let code, _):
                    let echoed = WebSocketFrameEncoder.closePayload(code: code ?? WebSocketFrameEncoder.normalClosure)
                    replies.yield(clientFrame(.close, echoed))
                    return
                }
            }
        }
    }

    static func clientFrame(_ opcode: WebSocketOpcode, _ payload: [UInt8]) -> [UInt8] {
        WebSocketFrameEncoder.encode(opcode, payload: payload, mask: WebSocketFrameEncoder.randomMask())
    }
}

/// Sends the upgrade request, holds inbound bytes until the response head is complete, and checks it.
/// Bytes after the head belong to the WebSocket stream and are passed on. The protocol logic lives in
/// `WebSocketHandshake`; this handler only buffers.
final class WebSocketUpgradeHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let request: [UInt8]
    private let key: String
    private let promise: EventLoopPromise<Void>
    private var head: [UInt8] = []
    private var sent = false
    private var completed = false

    init(request: [UInt8], key: String, promise: EventLoopPromise<Void>) {
        self.request = request
        self.key = key
        self.promise = promise
    }

    func handlerAdded(context: ChannelHandlerContext) {
        if context.channel.isActive {
            sendRequest(context: context)
        }
    }

    /// A channel that never connected, such as the losing attempt of happy eyeballs, is closed without
    /// becoming inactive; its promise must still complete.
    func handlerRemoved(context _: ChannelHandlerContext) {
        guard !completed else { return }
        completed = true
        promise.fail(ABError(.engineError, "the connection to the DevTools endpoint closed before the handshake"))
    }

    func channelActive(context: ChannelHandlerContext) {
        sendRequest(context: context)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !completed else {
            context.fireChannelRead(data)
            return
        }
        head.append(contentsOf: unwrapInboundIn(data).readableBytesView)
        do {
            guard let length = try WebSocketHandshake.responseHeadLength(in: head) else { return }
            try WebSocketHandshake.verify(responseHead: Array(head[..<length]), key: key)
            completed = true
            promise.succeed()
            if length < head.count {
                context.fireChannelRead(wrapInboundOut(context.channel.allocator.buffer(bytes: head[length...])))
            }
            head = []
        } catch {
            fail(error, context: context)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        fail(ABError(.engineError, "the DevTools endpoint closed the connection during the WebSocket handshake"),
             context: context)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        fail(error, context: context)
        context.fireErrorCaught(error)
    }

    private func sendRequest(context: ChannelHandlerContext) {
        guard !sent else { return }
        sent = true
        context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(bytes: request)), promise: nil)
    }

    private func fail(_ error: any Error, context: ChannelHandlerContext) {
        guard !completed else { return }
        completed = true
        context.close(promise: nil)
        promise.fail(error)
    }
}
