public import ABCore

/// A `ws://` URL on this machine.
public struct WebSocketURL: Sendable, Equatable, CustomStringConvertible {
    /// The host without IPv6 brackets, such as `127.0.0.1` or `::1`.
    public var host: String
    public var port: Int
    /// Path and query, starting with `/`.
    public var path: String

    public init(host: String, port: Int, path: String) {
        self.host = host
        self.port = port
        self.path = path
    }

    /// The value of the `Host` header: IPv6 hosts in brackets.
    public var authority: String {
        (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    }

    public var description: String { "ws://\(authority)\(path)" }
}

/// The opening handshake of RFC 6455, section 4: the client request and the checks on the server's answer.
public enum WebSocketHandshake {
    /// The fixed GUID that the server appends to the key before hashing it.
    static let acceptGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    /// A response head longer than this is refused.
    public static let maxHeadLength = 16 * 1024

    /// A random 16-byte key, Base64-encoded.
    public static func makeKey() -> String {
        var generator = SystemRandomNumberGenerator()
        return Base64.encode((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// The `Sec-WebSocket-Accept` value a server must answer `key` with.
    public static func acceptValue(forKey key: String) -> String {
        Base64.encode(SHA1.digest(Array((key + acceptGUID).utf8)))
    }

    /// The HTTP/1.1 upgrade request. No `Origin` header is sent, so Chrome does not need
    /// `--remote-allow-origins`.
    public static func request(for url: WebSocketURL, key: String) -> [UInt8] {
        let lines = [
            "GET \(url.path) HTTP/1.1",
            "Host: \(url.authority)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: \(key)",
            "Sec-WebSocket-Version: 13"
        ]
        return Array((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    /// The length of the response head including its blank line, or nil while it is incomplete.
    public static func responseHeadLength(in bytes: [UInt8]) throws(ABError) -> Int? {
        let terminator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
        if bytes.count >= 4 {
            for start in 0...(bytes.count - 4) where bytes[start..<start + 4].elementsEqual(terminator) {
                return start + 4
            }
        }
        guard bytes.count <= maxHeadLength else {
            throw ABError(.engineError, "the DevTools endpoint sent an HTTP response head over \(maxHeadLength) bytes")
        }
        return nil
    }

    /// Checks that the server switched to the WebSocket protocol and proved it read `key`.
    public static func verify(responseHead: [UInt8], key: String) throws(ABError) {
        let head = try HTTPResponseHead(parsing: responseHead)
        guard head.status == 101 else {
            throw ABError(
                .engineError, "the DevTools endpoint refused the WebSocket upgrade (HTTP \(head.status))",
                hint: "pass 127.0.0.1:<port>, or the webSocketDebuggerUrl of http://127.0.0.1:<port>/json/version")
        }
        guard head.value(of: "upgrade")?.lowercased() == "websocket",
            head.tokens(of: "connection").contains("upgrade")
        else {
            throw ABError(.engineError, "the DevTools endpoint answered 101 without upgrading to WebSocket")
        }
        guard head.value(of: "sec-websocket-accept") == acceptValue(forKey: key) else {
            throw ABError(.engineError, "the DevTools endpoint sent a wrong Sec-WebSocket-Accept value")
        }
        guard head.value(of: "sec-websocket-extensions") == nil, head.value(of: "sec-websocket-protocol") == nil else {
            throw ABError(.engineError, "the DevTools endpoint chose a WebSocket extension or subprotocol")
        }
    }
}

/// The status line and headers of an HTTP/1.1 response.
struct HTTPResponseHead {
    var status: Int
    /// Header names lowercased, in arrival order.
    var headers: [(name: String, value: String)]

    init(parsing bytes: [UInt8]) throws(ABError) {
        guard let text = String(validating: bytes, as: UTF8.self) else {
            throw ABError(.engineError, "the DevTools endpoint sent a response head that is not UTF-8")
        }
        let lines = text.split(separator: "\r\n", omittingEmptySubsequences: true)
        let statusParts = lines.first?.split(separator: " ", maxSplits: 2) ?? []
        guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/1."), let code = Int(statusParts[1]) else {
            throw ABError(.engineError, "the DevTools endpoint did not answer with HTTP/1.1")
        }
        self.status = code
        self.headers = lines.dropFirst().compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingWhitespace()
            return (name, value)
        }
    }

    func value(of name: String) -> String? {
        headers.first { $0.name == name }?.value
    }

    /// The comma-separated tokens of every header called `name`, lowercased.
    func tokens(of name: String) -> [String] {
        headers.filter { $0.name == name }.flatMap { header in
            header.value.split(separator: ",").map { $0.trimmingWhitespace().lowercased() }
        }
    }
}

extension StringProtocol {
    /// The text without leading and trailing spaces and tabs.
    func trimmingWhitespace() -> String {
        let isBlank: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        guard let start = firstIndex(where: { !isBlank($0) }), let end = lastIndex(where: { !isBlank($0) }) else {
            return ""
        }
        return String(self[start...end])
    }
}
