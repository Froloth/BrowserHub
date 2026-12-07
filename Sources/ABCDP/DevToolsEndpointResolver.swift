public import ABCore
public import NIOCore
internal import NIOHTTP1
internal import NIOPosix

/// Turns a `DevToolsEndpoint` into the browser's WebSocket URL, asking the DevTools HTTP server
/// (`GET /json/version`) when the endpoint is not a WebSocket URL already.
public enum DevToolsEndpointResolver {
    /// A `/json/version` body larger than this is refused.
    static let maxBodyLength = 1024 * 1024

    public static func resolve(
        _ endpoint: DevToolsEndpoint,
        group: any EventLoopGroup
    ) async throws(ABError) -> WebSocketURL {
        switch endpoint {
        case .webSocket(let url):
            return url
        case let .discovery(host, port):
            let body = try await fetchVersion(host: host, port: port, group: group)
            return try webSocketURL(fromVersionBody: body)
        }
    }

    /// Reads `webSocketDebuggerUrl` from a `/json/version` body. It must be a loopback `ws://` URL too.
    public static func webSocketURL(fromVersionBody body: [UInt8]) throws(ABError) -> WebSocketURL {
        guard let version = try? JSONCoding.decode(JSONValue.self, from: body),
            let raw = version["webSocketDebuggerUrl"]?.stringValue
        else {
            throw ABError(
                .engineError, "the DevTools endpoint's /json/version has no webSocketDebuggerUrl",
                hint: "check that the port belongs to a Chromium browser started with --remote-debugging-port")
        }
        guard case .webSocket(let url) = try DevToolsEndpoint.parse(raw) else {
            throw ABError(.engineError, "the DevTools endpoint reported a webSocketDebuggerUrl that is not ws://")
        }
        return url
    }

    private static func fetchVersion(
        host: String,
        port: Int,
        group: any EventLoopGroup
    ) async throws(ABError) -> [UInt8] {
        let authority = WebSocketURL(host: host, port: port, path: "/").authority
        do {
            let channel = try await ClientBootstrap(group: group)
                .connectTimeout(.seconds(5))
                .connect(host: host, port: port) { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHTTPClientHandlers()
                        return try NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>(
                            wrappingChannelSynchronously: channel)
                    }
                }
            let (status, body) = try await channel.executeThenClose { inbound, outbound in
                var head = HTTPRequestHead(version: .http1_1, method: .GET, uri: "/json/version")
                head.headers.add(name: "Host", value: authority)
                head.headers.add(name: "Accept", value: "application/json")
                head.headers.add(name: "Connection", value: "close")
                try await outbound.write(.head(head))
                try await outbound.write(.end(nil))
                return try await readResponse(inbound)
            }
            guard status == 200 else {
                throw ABError(.engineError, "GET http://\(authority)/json/version answered HTTP \(status)")
            }
            return body
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(
                .engineError, "cannot reach the DevTools endpoint at \(authority): \(error)",
                hint: "start the browser with --remote-debugging-port=\(port), or check the port", retryable: true)
        }
    }

    private static func readResponse(
        _ inbound: NIOAsyncChannelInboundStream<HTTPClientResponsePart>
    ) async throws -> (UInt, [UInt8]) {
        var status: UInt = 0
        var body: [UInt8] = []
        for try await part in inbound {
            switch part {
            case .head(let head):
                status = head.status.code
            case .body(let buffer):
                body.append(contentsOf: buffer.readableBytesView)
                guard body.count <= maxBodyLength else {
                    throw ABError(.engineError, "the DevTools endpoint's /json/version is over \(maxBodyLength) bytes")
                }
            case .end:
                return (status, body)
            }
        }
        throw ABError(.engineError, "the DevTools endpoint closed the connection before answering /json/version")
    }
}
