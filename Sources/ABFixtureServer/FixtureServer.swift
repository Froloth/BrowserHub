public import NIOCore
internal import NIOHTTP1
public import NIOPosix

/// A canned HTTP response.
public struct FixtureResponse: Sendable, Equatable {
    public var status: Int
    public var contentType: String
    public var body: String

    public init(status: Int = 200, contentType: String = "text/html; charset=utf-8", body: String) {
        self.status = status
        self.contentType = contentType
        self.body = body
    }
}

/// A local HTTP server for deterministic integration tests.
///
/// It listens on `127.0.0.1` with a system-chosen port. The same server answers for `localhost`,
/// which browsers treat as a different site, so pages can embed cross-site frames.
public final class FixtureServer: Sendable {
    /// Maps a request path to a response. The port is passed so pages can build absolute URLs.
    public typealias Routes = @Sendable (_ path: String, _ port: Int) -> FixtureResponse?

    public let port: Int
    private let channel: any Channel

    private init(port: Int, channel: any Channel) {
        self.port = port
        self.channel = channel
    }

    public static func start(
        group: MultiThreadedEventLoopGroup,
        routes: @escaping Routes = FixturePages.response
    ) async throws -> FixtureServer {
        let channel = try await ServerBootstrap(group: group)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(FixtureHandler(routes: routes))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        guard let port = channel.localAddress?.port else {
            try await channel.close()
            throw FixtureServerError.noPort
        }
        return FixtureServer(port: port, channel: channel)
    }

    public func stop() async {
        try? await channel.close()
    }

    /// Absolute URL of a fixture path. Use `host: "localhost"` for the cross-site variant.
    public func url(_ path: String, host: String = "127.0.0.1") -> String {
        "http://\(host):\(port)\(path)"
    }
}

public enum FixtureServerError: Error, Sendable {
    case noPort
}

final class FixtureHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let routes: FixtureServer.Routes

    init(routes: @escaping FixtureServer.Routes) {
        self.routes = routes
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .head(let request) = unwrapInboundIn(data) else { return }
        let path = String(request.uri.prefix { $0 != "?" && $0 != "#" })
        let port = context.channel.localAddress?.port ?? 0
        let response =
            routes(path, port)
            ?? FixtureResponse(status: 404, contentType: "text/plain; charset=utf-8", body: "not found: \(path)")

        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: response.contentType)
        headers.add(name: "Content-Length", value: String(response.body.utf8.count))
        headers.add(name: "Cache-Control", value: "no-store")
        let head = HTTPResponseHead(
            version: request.version, status: HTTPResponseStatus(statusCode: response.status), headers: headers)
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        context.write(
            wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(string: response.body)))), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }
}
