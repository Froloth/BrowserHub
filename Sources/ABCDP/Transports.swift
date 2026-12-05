public import ABCore
public import ABTransport
public import NIOCore
internal import Synchronization

/// CDP over the two descriptors of `--remote-debugging-pipe`.
public struct PipeTransport: CDPTransport {
    private let channel: FrameChannel

    public init(channel: FrameChannel) {
        self.channel = channel
    }

    public func run(
        outbound: AsyncStream<[UInt8]>,
        onFrame: @escaping @Sendable ([UInt8]) async -> Void
    ) async throws {
        try await channel.executeThenClose { inbound, writer in
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await frame in outbound {
                        try await writer.write(frame)
                    }
                }
                group.addTask {
                    for try await frame in inbound {
                        await onFrame(frame)
                    }
                }
                // Either side ending means the connection is over: stop the other one too.
                defer { group.cancelAll() }
                try await group.next()
            }
        }
    }
}

/// An in-memory transport for tests: records what was sent and replays scripted replies.
public final class ScriptedTransport: CDPTransport {
    /// Returns the messages to deliver in reply to one command.
    public typealias Responder = @Sendable (CDPCommand) -> [JSONValue]

    private let responder: Responder?
    private let inboundStream: AsyncStream<[UInt8]>
    private let inbound: AsyncStream<[UInt8]>.Continuation
    private let sent = Mutex<[CDPCommand]>([])

    public init(responder: Responder? = nil) {
        self.responder = responder
        (self.inboundStream, self.inbound) = AsyncStream<[UInt8]>.makeStream()
    }

    /// Every command written so far, in order.
    public var sentCommands: [CDPCommand] {
        sent.withLock { $0 }
    }

    /// Delivers one message as if the browser had sent it.
    public func deliver(_ message: JSONValue) {
        guard let frame = try? JSONCoding.encode(message) else { return }
        inbound.yield(frame)
    }

    /// Delivers raw bytes, for malformed-input tests.
    public func deliver(rawFrame frame: [UInt8]) {
        inbound.yield(frame)
    }

    /// Ends the inbound side, as when the browser exits.
    public func finish() {
        inbound.finish()
    }

    public func run(
        outbound: AsyncStream<[UInt8]>,
        onFrame: @escaping @Sendable ([UInt8]) async -> Void
    ) async throws {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [self] in
                for await frame in outbound {
                    guard let command = try? JSONCoding.decode(CDPCommand.self, from: frame) else { continue }
                    sent.withLock { $0.append(command) }
                    for reply in responder?(command) ?? [] {
                        deliver(reply)
                    }
                }
            }
            group.addTask { [inboundStream] in
                for await frame in inboundStream {
                    await onFrame(frame)
                }
            }
            defer { group.cancelAll() }
            await group.next()
        }
    }
}
