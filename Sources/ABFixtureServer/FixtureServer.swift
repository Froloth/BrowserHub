internal import NIOCore
internal import NIOHTTP1
public import NIOPosix

public struct FixtureRequest: Sendable, Equatable {
    public var method: String
    public var uri: String
    public var path: String
    public var query: String
    public var headers: [(String, String)]
    public var body: String
    public var port: Int

    public init(
        method: String,
        uri: String,
        path: String,
        query: String = "",
        headers: [(String, String)] = [],
        body: String = "",
        port: Int
    ) {
        self.method = method
        self.uri = uri
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
        self.port = port
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.method == rhs.method && lhs.uri == rhs.uri && lhs.path == rhs.path && lhs.query == rhs.query
            && lhs.body == rhs.body && lhs.port == rhs.port
            && lhs.headers.map(\.0) == rhs.headers.map(\.0) && lhs.headers.map(\.1) == rhs.headers.map(\.1)
    }

    public func header(_ name: String) -> String? {
        let needle = name.lowercased()
        return headers.first { $0.0.lowercased() == needle }?.1
    }

    public func cookie(_ name: String) -> String? {
        guard let header = header("cookie") else { return nil }
        for part in header.split(separator: ";") {
            var trimmed = part.drop(while: \.isWhitespace)
            while trimmed.last?.isWhitespace == true {
                trimmed = trimmed.dropLast()
            }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            if trimmed[..<eq] == name {
                return String(trimmed[trimmed.index(after: eq)...])
            }
        }
        return nil
    }
}

/// A canned HTTP response.
public struct FixtureResponse: Sendable, Equatable {
    public var status: Int
    public var contentType: String
    public var headers: [(String, String)]
    public var body: String

    public init(
        status: Int = 200,
        contentType: String = "text/html; charset=utf-8",
        headers: [(String, String)] = [],
        body: String
    ) {
        self.status = status
        self.contentType = contentType
        self.headers = headers
        self.body = body
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status == rhs.status && lhs.contentType == rhs.contentType && lhs.body == rhs.body
            && lhs.headers.map(\.0) == rhs.headers.map(\.0) && lhs.headers.map(\.1) == rhs.headers.map(\.1)
    }
}

/// A local HTTP server for deterministic integration tests.
///
/// It listens on `127.0.0.1` with a system-chosen port. The same server answers for `localhost`,
/// which browsers treat as a different site, so pages can embed cross-site frames.
public final class FixtureServer: Sendable {
    /// Maps a request path to a response. The port is passed so pages can build absolute URLs.
    public typealias Routes = @Sendable (_ path: String, _ port: Int) -> FixtureResponse?
    public typealias RequestRoutes = @Sendable (FixtureRequest) -> FixtureResponse?

    public let port: Int
    private let channel: any Channel

    private init(port: Int, channel: any Channel) {
        self.port = port
        self.channel = channel
    }

    public static func start(
        group: MultiThreadedEventLoopGroup,
        handler: @escaping RequestRoutes = FixtureGatePages.handle
    ) async throws -> FixtureServer {
        let serverChannel = try await ServerBootstrap(group: group)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { child in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.configureHTTPServerPipeline()
                    try child.pipeline.syncOperations.addHandler(FixtureHandler(handler: handler))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        guard let boundPort = serverChannel.localAddress?.port else {
            try await serverChannel.close()
            throw FixtureServerError.noPort
        }
        return FixtureServer(port: boundPort, channel: serverChannel)
    }

    public static func start(
        group: MultiThreadedEventLoopGroup,
        routes: @escaping Routes
    ) async throws -> FixtureServer {
        try await start(group: group) { request in
            routes(request.path, request.port)
        }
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

    private let handler: FixtureServer.RequestRoutes
    private var requestHead: HTTPRequestHead?
    private var bodyBuffer: ByteBuffer?

    init(handler: @escaping FixtureServer.RequestRoutes) {
        self.handler = handler
    }

    private static func makeRequest(head: HTTPRequestHead, body: String, port: Int) -> FixtureRequest {
        let uri = head.uri
        let questionIndex = uri.firstIndex(of: "?")
        let hashIndex = uri.firstIndex(of: "#")
        let pathEnd = [questionIndex, hashIndex].compactMap(\.self).min() ?? uri.endIndex
        let path = String(uri[..<pathEnd])
        let query: String
        if let questionIndex {
            let afterQ = uri.index(after: questionIndex)
            let queryEnd = hashIndex.map { $0 >= afterQ ? $0 : uri.endIndex } ?? uri.endIndex
            query = String(uri[afterQ..<queryEnd])
        } else {
            query = ""
        }
        return FixtureRequest(
            method: head.method.rawValue,
            uri: uri,
            path: path,
            query: query,
            headers: head.headers.map { ($0.name, $0.value) },
            body: body,
            port: port
        )
    }

    private func send(_ response: FixtureResponse, version: HTTPVersion, context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: response.contentType)
        headers.add(name: "Content-Length", value: String(response.body.utf8.count))
        headers.add(name: "Cache-Control", value: "no-store")
        for (name, value) in response.headers {
            headers.add(name: name, value: value)
        }
        let responseHead = HTTPResponseHead(
            version: version, status: HTTPResponseStatus(statusCode: response.status), headers: headers)
        context.write(wrapOutboundOut(.head(responseHead)), promise: nil)
        context.write(
            wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(string: response.body)))),
            promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let head):
            requestHead = head
            bodyBuffer = context.channel.allocator.buffer(capacity: 0)
        case .body(var chunk):
            bodyBuffer?.writeBuffer(&chunk)
        case .end:
            guard let head = requestHead else { return }
            let body = bodyBuffer.map { buffer in
                buffer.getString(at: buffer.readerIndex, length: buffer.readableBytes) ?? ""
            } ?? ""
            requestHead = nil
            bodyBuffer = nil

            let request = Self.makeRequest(head: head, body: body, port: context.channel.localAddress?.port ?? 0)
            let response =
                handler(request)
                ?? FixtureResponse(
                    status: 404, contentType: "text/plain; charset=utf-8", body: "not found: \(request.path)")
            send(response, version: head.version, context: context)
        }
    }
}
