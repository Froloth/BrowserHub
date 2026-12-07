public import ABCore

/// Where an externally started browser listens for DevTools clients. Only loopback hosts are accepted:
/// the DevTools protocol has no authentication, and plain `ws://` must not leave the machine.
public enum DevToolsEndpoint: Sendable, Equatable {
    /// A browser WebSocket URL, such as `ws://127.0.0.1:9222/devtools/browser/<id>`.
    case webSocket(WebSocketURL)
    /// An HTTP DevTools server whose `/json/version` names the browser WebSocket URL.
    case discovery(host: String, port: Int)

    public static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
    static let maxLength = 2048

    private static let usage =
        "pass ws://127.0.0.1:<port>/devtools/browser/<id>, http://127.0.0.1:<port>, or 127.0.0.1:<port> "
        + "of a browser started with --remote-debugging-port=<port>"

    /// Parses an endpoint: `ws://host:port/path`, `http://host:port`, `host:port`, or a bare port on 127.0.0.1.
    public static func parse(_ text: String) throws(ABError) -> Self {
        guard !text.isEmpty, text.utf8.count <= maxLength else {
            throw invalid("the endpoint must have 1 to \(maxLength) bytes")
        }
        guard text.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            throw invalid("the endpoint must be printable ASCII without spaces")
        }
        let lowered = text.lowercased()
        if lowered.hasPrefix("wss://") || lowered.hasPrefix("https://") {
            throw ABError(
                .invalidArguments, "TLS DevTools endpoints (wss://, https://) are not supported",
                hint: "DevTools servers listen on plain loopback sockets; " + usage)
        }
        if lowered.hasPrefix("ws://") {
            let (authority, path) = splitAuthority(String(text.dropFirst(5)))
            let (host, port) = try parseAuthority(authority, defaultPort: 80)
            return .webSocket(WebSocketURL(host: host, port: port, path: try checkedPath(path)))
        }
        if lowered.hasPrefix("http://") {
            let (authority, _) = splitAuthority(String(text.dropFirst(7)))
            let (host, port) = try parseAuthority(authority, defaultPort: 80)
            return .discovery(host: host, port: port)
        }
        if text.contains("://") {
            throw invalid("unsupported scheme in \(text.prefix(64))")
        }
        if text.allSatisfy(\.isNumber) {
            return .discovery(host: "127.0.0.1", port: try parsePort(Substring(text)))
        }
        let (authority, path) = splitAuthority(text)
        guard path.isEmpty || path == "/" else { throw invalid("a host:port endpoint has no path") }
        let (host, port) = try parseAuthority(authority, defaultPort: nil)
        return .discovery(host: host, port: port)
    }

    /// Splits `host:port/path` at the first `/`.
    private static func splitAuthority(_ rest: String) -> (String, String) {
        guard let slash = rest.firstIndex(of: "/") else { return (rest, "") }
        return (String(rest[..<slash]), String(rest[slash...]))
    }

    private static func parseAuthority(_ authority: String, defaultPort: Int?) throws(ABError) -> (String, Int) {
        guard !authority.contains("@") else { throw invalid("the endpoint must not carry credentials") }
        let host: Substring
        var portText: Substring?
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { throw invalid("an IPv6 host is missing its ]") }
            host = authority[authority.index(after: authority.startIndex)..<close]
            let rest = authority[authority.index(after: close)...]
            guard rest.isEmpty || rest.hasPrefix(":") else { throw invalid("unexpected text after the IPv6 host") }
            portText = rest.isEmpty ? nil : rest.dropFirst()
        } else if let colon = authority.lastIndex(of: ":") {
            host = authority[..<colon]
            portText = authority[authority.index(after: colon)...]
        } else {
            host = Substring(authority)
        }
        let name = host.lowercased()
        guard loopbackHosts.contains(name) else {
            throw ABError(
                .invalidArguments, "the DevTools endpoint must be on this machine, not \(host.prefix(64))",
                hint: "use 127.0.0.1, localhost, or [::1]; " + usage)
        }
        if let portText {
            return (name, try parsePort(portText))
        }
        guard let defaultPort else { throw invalid("the endpoint needs a port") }
        return (name, defaultPort)
    }

    private static func parsePort(_ text: Substring) throws(ABError) -> Int {
        guard let port = Int(text), (1...65_535).contains(port) else {
            throw invalid("the port must be a number from 1 to 65535")
        }
        return port
    }

    private static func checkedPath(_ path: String) throws(ABError) -> String {
        guard !path.contains("#") else { throw invalid("a WebSocket URL has no fragment") }
        return path.isEmpty ? "/" : path
    }

    private static func invalid(_ message: String) -> ABError {
        ABError(.invalidArguments, "invalid DevTools endpoint: \(message)", hint: usage)
    }
}
