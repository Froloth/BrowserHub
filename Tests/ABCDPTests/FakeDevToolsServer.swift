import ABCDP
import ABCore
import NIOCore
import NIOPosix
import Synchronization

/// What the fake DevTools server does besides answering commands.
struct FakeDevToolsBehavior: Sendable {
    /// Answer the upgrade request with 403.
    var rejectUpgrade = false
    /// Send a ping with this payload right after the handshake.
    var pingAfterHandshake: [UInt8]?
    /// Send every reply in two fragments with a ping between them.
    var fragmentReplies = false
    /// Answer `Browser.getVersion` with a close frame instead.
    var closeOnVersion = false
}

/// What the fake server saw.
struct FakeDevToolsLog: Sendable {
    var methods: [String] = []
    var pongs: [[UInt8]] = []
    var closeCodes: [UInt16?] = []
    var versionRequests = 0
    var upgrades = 0
    var openConnections = 0
}

/// A loopback stand-in for a browser's DevTools server: `GET /json/version` and the browser WebSocket,
/// built on the codec under test in its server role.
final class FakeDevToolsServer: Sendable {
    let port: Int
    private let channel: any Channel
    private let state = Mutex(FakeDevToolsLog())
    private let children = Mutex<[any Channel]>([])

    private init(port: Int, channel: any Channel) {
        self.port = port
        self.channel = channel
    }

    static func start(group: any EventLoopGroup, behavior: FakeDevToolsBehavior = .init()) async throws -> Self {
        let box = FakeDevToolsBox()
        let listener = try await ServerBootstrap(group: group)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { child in
                box.server?.children.withLock { $0.append(child) }
                return child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(FakeDevToolsHandler(box: box, behavior: behavior))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let server = Self(port: listener.localAddress?.port ?? 0, channel: listener)
        box.set(server)
        return server
    }

    var log: FakeDevToolsLog { state.withLock { $0 } }

    var browserURL: String { "ws://127.0.0.1:\(port)/devtools/browser/fake" }

    func record(_ change: (inout FakeDevToolsLog) -> Void) {
        state.withLock { change(&$0) }
    }

    /// Drops every client connection, as a browser that quits does.
    func dropConnections() {
        for child in children.withLock({ $0 }) {
            child.close(promise: nil)
        }
    }

    func stop() async {
        dropConnections()
        try? await channel.close()
    }
}

/// Hands the server object to handlers created before `start` returns.
final class FakeDevToolsBox: Sendable {
    private let value = Mutex<FakeDevToolsServer?>(nil)

    var server: FakeDevToolsServer? { value.withLock { $0 } }

    func set(_ server: FakeDevToolsServer) {
        value.withLock { $0 = server }
    }
}

final class FakeDevToolsHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let box: FakeDevToolsBox
    private let behavior: FakeDevToolsBehavior
    private var head: [UInt8] = []
    private var decoder: WebSocketFrameDecoder?

    init(box: FakeDevToolsBox, behavior: FakeDevToolsBehavior) {
        self.box = box
        self.behavior = behavior
    }

    func channelActive(context: ChannelHandlerContext) {
        box.server?.record { $0.openConnections += 1 }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        box.server?.record { $0.openConnections -= 1 }
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let bytes = Array(unwrapInboundIn(data).readableBytesView)
        if decoder != nil {
            readFrames(bytes, context: context)
            return
        }
        head += bytes
        guard let length = try? WebSocketHandshake.responseHeadLength(in: head) else { return }
        let request = String(validating: head[..<length], as: UTF8.self) ?? ""
        let rest = Array(head[length...])
        head = []
        if request.hasPrefix("GET /json/version ") {
            box.server?.record { $0.versionRequests += 1 }
            let port = box.server?.port ?? 0
            let url = "ws://localhost:\(port)/devtools/browser/fake"
            let body = #"{"Browser":"FakeChrome/1.0","webSocketDebuggerUrl":"\#(url)"}"#
            let status = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(body.utf8.count)\r\n\r\n"
            sendAndClose(status + body, context: context)
            return
        }
        upgrade(request, rest: rest, context: context)
    }

    private func upgrade(_ request: String, rest: [UInt8], context: ChannelHandlerContext) {
        let keyLine = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("sec-websocket-key:") }
        guard !behavior.rejectUpgrade, let keyLine else {
            sendAndClose("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n", context: context)
            return
        }
        let key = keyLine.dropFirst("sec-websocket-key:".count).trimmingCharacters(in: " ")
        box.server?.record { $0.upgrades += 1 }
        send(
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Accept: \(WebSocketHandshake.acceptValue(forKey: key))\r\n\r\n",
            context: context)
        decoder = WebSocketFrameDecoder(role: .server)
        if let ping = behavior.pingAfterHandshake {
            write(WebSocketFrameEncoder.encode(.ping, payload: ping, mask: nil), context: context)
        }
        if !rest.isEmpty {
            readFrames(rest, context: context)
        }
    }

    private func readFrames(_ bytes: [UInt8], context: ChannelHandlerContext) {
        guard var current = decoder, let messages = try? current.append(bytes) else {
            context.close(promise: nil)
            return
        }
        decoder = current
        for message in messages {
            switch message {
            case .text(let payload):
                answer(payload, context: context)
            case .pong(let payload):
                box.server?.record { $0.pongs.append(payload) }
            case .close(let code, _):
                box.server?.record { $0.closeCodes.append(code) }
                context.close(promise: nil)
            case .binary, .ping:
                continue
            }
        }
    }

    private func answer(_ payload: [UInt8], context: ChannelHandlerContext) {
        guard let command = try? JSONCoding.decode(JSONValue.self, from: payload),
            let id = command["id"], let method = command["method"]?.stringValue
        else { return }
        box.server?.record { $0.methods.append(method) }
        if method == "Browser.getVersion", behavior.closeOnVersion {
            write(WebSocketFrameEncoder.encode(.close, payload: [0x03, 0xE9], mask: nil), context: context)
            return
        }
        let result: JSONValue =
            method == "Browser.getVersion"
            ? ["product": "FakeChrome/1.0", "protocolVersion": "1.3", "userAgent": "Mozilla/5.0 HeadlessChrome/1.0"]
            : [:]
        let reply = (try? JSONCoding.encode(JSONValue.object(["id": id, "result": result]))) ?? []
        guard behavior.fragmentReplies, reply.count > 2 else {
            write(WebSocketFrameEncoder.encode(.text, payload: reply, mask: nil), context: context)
            return
        }
        let half = reply.count / 2
        let first = WebSocketFrameEncoder.encode(.text, payload: Array(reply[..<half]), fin: false, mask: nil)
        let last = WebSocketFrameEncoder.encode(.continuation, payload: Array(reply[half...]), mask: nil)
        write(first, context: context)
        write(WebSocketFrameEncoder.encode(.ping, payload: [7], mask: nil), context: context)
        write(last, context: context)
    }

    private func send(_ text: String, context: ChannelHandlerContext) {
        write(Array(text.utf8), context: context)
    }

    private func sendAndClose(_ text: String, context: ChannelHandlerContext) {
        let channel = context.channel
        let promise = context.eventLoop.makePromise(of: Void.self)
        promise.futureResult.whenComplete { _ in channel.close(promise: nil) }
        context.writeAndFlush(wrapOutboundOut(channel.allocator.buffer(bytes: Array(text.utf8))), promise: promise)
    }

    private func write(_ bytes: [UInt8], context: ChannelHandlerContext) {
        context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(bytes: bytes)), promise: nil)
    }
}

extension Substring {
    func trimmingCharacters(in character: Character) -> String {
        String(drop { $0 == character }.reversed().drop { $0 == character }.reversed())
    }
}
