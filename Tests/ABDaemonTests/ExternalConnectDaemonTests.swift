import ABCDP
import ABCore
import ABProtocol
import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing

@testable import ABDaemon

/// `SessionManager.connect` against a loopback stand-in for an externally started browser.
@Suite struct ExternalConnectDaemonTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private static func withManager(
        _ body: (SessionManager, FakeBrowserEndpoint, String) async throws -> Void
    ) async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("abext-\(UUID().uuidString.prefix(8))")
        let paths = try AppPaths.resolve(environment: ["BROWSERHUB_HOME": home.path], userHome: home.path)
        let manager = SessionManager(paths: paths, environment: [:], group: group)
        let endpoint = try await FakeBrowserEndpoint.start(group: group)
        do {
            try await body(manager, endpoint, home.path)
        } catch {
            await manager.closeAll()
            await endpoint.stop()
            try? FileManager.default.removeItem(at: home)
            throw error
        }
        await manager.closeAll()
        await endpoint.stop()
        try? FileManager.default.removeItem(at: home)
    }

    private static func eventually(_ condition: () async -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while await !condition(), clock.now < deadline {
            try await clock.sleep(for: .milliseconds(10))
        }
    }

    @Test func connectAttachesWithoutAProcessAndCloseOnlyDisconnects() async throws {
        try await Self.withManager { manager, endpoint, home in
            let opened = try await manager.connect(SessionID("ext"), endpoint: "127.0.0.1:\(endpoint.port)")
            #expect(opened.created)
            #expect(opened.session.state == .running)
            #expect(opened.session.browser.pid == 0)
            #expect(opened.session.browser.product == "FakeChrome/1.0")
            #expect(opened.session.browser.headless)
            // The user's browser keeps its download settings: nothing but the version is asked for.
            #expect(endpoint.methods == ["Browser.getVersion"])
            // No pid file: the janitor of a later daemon must never signal a browser it did not start.
            #expect(!FileManager.default.fileExists(atPath: home + "/sessions/ext/browser.json"))
            #expect(await manager.list().map(\.id.rawValue) == ["ext"])

            let again = await #expect(throws: ABError.self) {
                try await manager.connect(SessionID("ext"), endpoint: "127.0.0.1:\(endpoint.port)")
            }
            #expect(again?.message == "session ext is already open")

            try await manager.close(try SessionID("ext"))
            try await Self.eventually { endpoint.openConnections == 0 }
            #expect(endpoint.openConnections == 0)
            #expect(!endpoint.methods.contains("Browser.close"))
        }
    }

    @Test func onlyTheLeaseHolderCanReadTheLiveGate() async throws {
        try await Self.withManager { manager, endpoint, _ in
            let session = try SessionID("ext")
            _ = try await manager.connect(session, endpoint: endpoint.browserURL)
            _ = try await manager.takeOver(session, owner: .cli, headed: false)
            let unattached = try await manager.controlStatus(of: session, owner: .cli)
            #expect(unattached.held == true && unattached.liveGate == nil)

            let router = Router(
                configuration: try DaemonConfiguration(paths: await manager.paths, buildID: "test", environment: [:]),
                sessions: manager, shutdown: ShutdownRequest())
            var move = HumanInputParams(session: session, owner: .cli, action: .mouseMove)
            move.x = 10
            move.y = 10
            _ = try await router.humanInput(move)
            let before = endpoint.methods
            let anonymous = try await manager.controlStatus(of: session, owner: nil)
            let other = try await manager.controlStatus(of: session, owner: ControlOwner("other"))
            #expect(anonymous.liveGate == nil && other.liveGate == nil)
            #expect(endpoint.methods == before)
            let status = try await manager.controlStatus(of: session, owner: .cli)
            #expect(status.held == true && status.gate == nil)
            #expect(status.liveGate == GateInfo(kind: .auth, marker: "url:login.taobao.com", tab: .first))
        }
    }

    @Test func relaunchIsRefusedForAnExternalBrowser() async throws {
        try await Self.withManager { manager, endpoint, _ in
            let params = SessionConnectParams(
                session: try SessionID("ext"), endpoint: endpoint.browserURL,
                policy: PolicyConfig(allowDomains: ["example.com"]))
            let opened = try await manager.connect(params)
            #expect(opened.session.policy?.allowDomains == ["example.com"])
            let refusal = await #expect(throws: ABError.self) {
                try await manager.relaunch(SessionID("ext"), headless: false)
            }
            #expect(refusal?.code == .invalidArguments)
            #expect(refusal?.message.contains("cannot be relaunched") == true)
            #expect(await manager.list().first?.state == .running)
            #expect(!endpoint.methods.contains("Browser.close"))
        }
    }

    @Test func aDroppedConnectionMarksTheSessionCrashedAndConnectReplacesIt() async throws {
        try await Self.withManager { manager, endpoint, _ in
            _ = try await manager.connect(SessionID("ext"), endpoint: endpoint.browserURL)
            endpoint.dropConnections()
            try await Self.eventually { await manager.list().first?.state == .crashed }
            #expect(await manager.list().first?.state == .crashed)

            let reopened = try await manager.connect(SessionID("ext"), endpoint: endpoint.browserURL)
            #expect(reopened.session.state == .running)
            #expect(await manager.list().count == 1)
        }
    }

    @Test func badEndpointsFailBeforeAnySessionExists() async throws {
        try await Self.withManager { manager, endpoint, _ in
            let tls = await #expect(throws: ABError.self) {
                try await manager.connect(SessionID("ext"), endpoint: "wss://127.0.0.1:\(endpoint.port)/x")
            }
            #expect(tls?.code == .invalidArguments)
            let remote = await #expect(throws: ABError.self) {
                try await manager.connect(SessionID("ext"), endpoint: "ws://198.51.100.7:9222/devtools/browser/x")
            }
            #expect(remote?.code == .invalidArguments)
            #expect(await manager.list().isEmpty)
            #expect(endpoint.methods.isEmpty)
        }
    }
}

/// The smallest browser WebSocket endpoint `SessionManager.connect` needs: the handshake, a reply to every
/// command, and a record of the methods it saw.
final class FakeBrowserEndpoint: Sendable {
    let port: Int
    private let listener: any Channel
    private let seen = Mutex<[String]>([])
    private let open = Mutex<[ObjectIdentifier: any Channel]>([:])

    private init(port: Int, listener: any Channel) {
        self.port = port
        self.listener = listener
    }

    /// Lets handlers reach the endpoint object, which exists only once the listener is bound.
    private final class Box: Sendable {
        let value = Mutex<FakeBrowserEndpoint?>(nil)
    }

    static func start(group: any EventLoopGroup) async throws -> FakeBrowserEndpoint {
        let box = Box()
        let channel = try await ServerBootstrap(group: group)
            .childChannelInitializer { child in
                child.eventLoop.makeCompletedFuture {
                    let owner = box.value.withLock { $0 }
                    try child.pipeline.syncOperations.addHandler(FakeBrowserHandler(owner: owner))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let endpoint = FakeBrowserEndpoint(port: channel.localAddress?.port ?? 0, listener: channel)
        box.value.withLock { $0 = endpoint }
        return endpoint
    }

    var browserURL: String { "ws://127.0.0.1:\(port)/devtools/browser/fake" }
    var methods: [String] { seen.withLock { $0 } }
    var openConnections: Int { open.withLock { $0.count } }

    func record(_ method: String) {
        seen.withLock { $0.append(method) }
    }

    func opened(_ channel: any Channel) {
        open.withLock { $0[ObjectIdentifier(channel)] = channel }
    }

    func closed(_ channel: any Channel) {
        open.withLock { $0[ObjectIdentifier(channel)] = nil }
    }

    func dropConnections() {
        for channel in open.withLock({ Array($0.values) }) {
            channel.close(promise: nil)
        }
    }

    func stop() async {
        dropConnections()
        try? await listener.close()
    }
}

final class FakeBrowserHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let owner: FakeBrowserEndpoint?
    private var head: [UInt8] = []
    private var decoder: WebSocketFrameDecoder?

    init(owner: FakeBrowserEndpoint?) {
        self.owner = owner
    }

    func channelActive(context: ChannelHandlerContext) {
        owner?.opened(context.channel)
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        owner?.closed(context.channel)
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let bytes = Array(unwrapInboundIn(data).readableBytesView)
        guard var current = decoder else {
            head += bytes
            guard let length = try? WebSocketHandshake.responseHeadLength(in: head),
                let request = String(validating: head[..<length], as: UTF8.self)
            else { return }
            if request.hasPrefix("GET /json/version ") {
                discover(context: context)
                return
            }
            let lines = request.split(separator: "\r\n")
            guard let keyLine = lines.first(where: { $0.lowercased().hasPrefix("sec-websocket-key:") }) else {
                context.close(promise: nil)
                return
            }
            let key = String(keyLine.dropFirst("sec-websocket-key:".count).filter { $0 != " " })
            let accept = WebSocketHandshake.acceptValue(forKey: key)
            write(
                Array("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n".utf8)
                    + Array("Sec-WebSocket-Accept: \(accept)\r\n\r\n".utf8),
                context: context)
            decoder = WebSocketFrameDecoder(role: .server)
            return
        }
        guard let messages = try? current.append(bytes) else {
            context.close(promise: nil)
            return
        }
        decoder = current
        for case .text(let payload) in messages {
            reply(to: payload, context: context)
        }
    }

    /// Answers `GET /json/version` the way Chrome does, then closes.
    private func discover(context: ChannelHandlerContext) {
        let url = owner?.browserURL ?? ""
        let body = #"{"Browser":"FakeChrome/1.0","webSocketDebuggerUrl":"\#(url)"}"#
        let bytes = Array("HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        let channel = context.channel
        let promise = context.eventLoop.makePromise(of: Void.self)
        promise.futureResult.whenComplete { _ in channel.close(promise: nil) }
        context.writeAndFlush(wrapOutboundOut(channel.allocator.buffer(bytes: bytes)), promise: promise)
    }

    private func reply(to payload: [UInt8], context: ChannelHandlerContext) {
        guard let command = try? JSONCoding.decode(JSONValue.self, from: payload),
            let id = command["id"], let method = command["method"]?.stringValue
        else { return }
        owner?.record(method)
        let result: JSONValue = switch method {
        case "Browser.getVersion":
            ["product": "FakeChrome/1.0", "protocolVersion": "1.3", "userAgent": "Mozilla/5.0 HeadlessChrome/1"]
        case "Target.createTarget": ["targetId": "page"]
        case "Target.attachToTarget": ["sessionId": "attached"]
        case "Page.getFrameTree": ["frameTree": ["frame": ["id": "frame", "loaderId": "loader"]]]
        case "Page.createIsolatedWorld": ["executionContextId": 1]
        case "Runtime.evaluate": ["result": ["type": "object", "value": ["url": "https://login.taobao.com/"]]]
        default: [:]
        }
        let bytes = (try? JSONCoding.encode(JSONValue.object(["id": id, "result": result]))) ?? []
        write(WebSocketFrameEncoder.encode(.text, payload: bytes, mask: nil), context: context)
    }

    private func write(_ bytes: [UInt8], context: ChannelHandlerContext) {
        context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(bytes: bytes)), promise: nil)
    }
}
