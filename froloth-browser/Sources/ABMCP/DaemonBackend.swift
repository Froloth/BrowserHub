public import ABClient
public import ABCore
public import ABProtocol

/// Runs tool calls against the `browserctl` daemon through `DaemonClient`, one connection per call.
public struct DaemonBackend: MCPBackend {
    /// Commands that do not start a daemon: without one there is nothing to show or stop.
    public static let methodsWithoutAutoStart: Set<RPCMethod> = [.daemonStatus, .daemonStop, .sessionList]

    private let client: DaemonClient

    public init(client: DaemonClient) {
        self.client = client
    }

    public func call(_ method: RPCMethod, params: JSONValue?) async throws(ABError) -> JSONValue {
        let autoStart = !Self.methodsWithoutAutoStart.contains(method)
        let result = try await client.withConnection(autoStart: autoStart) { connection throws(ABError) in
            if let params {
                return try await connection.call(method, params: params, as: JSONValue.self)
            }
            return try await connection.call(method, as: JSONValue.self)
        }
        if method == .daemonStop, result != nil {
            // Answer only once the daemon and its browsers are gone, as `froloth-browser daemon stop` does.
            try await client.waitUntilStopped()
        }
        return Self.shape(result, of: method)
    }

    /// The daemon commands that may run without a daemon answer with the same shapes as the CLI's
    /// `--json` output, running or not; every other result passes through unchanged.
    static func shape(_ result: JSONValue?, of method: RPCMethod) -> JSONValue {
        switch method {
        case .daemonStatus:
            result.map { ["running": true, "daemon": $0] } ?? ["running": false]
        case .daemonStop:
            ["stopped": .bool(result != nil)]
        case .sessionList:
            result ?? ["sessions": []]
        default:
            result ?? .null
        }
    }
}
