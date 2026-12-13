internal import ABClient
internal import ABCore
internal import ABProtocol
internal import ABSystem
internal import NIOPosix

/// The bridge's way to the BrowserHub daemon: one JSON-RPC request, one result.
protocol RemoteDaemonLink: Sendable {
    func call(_ method: RPCMethod, params: JSONValue?) async throws -> JSONValue
}

extension RemoteDaemonLink {
    func call<Result: Decodable>(
        _ method: RPCMethod, _ params: some Encodable, as type: Result.Type
    ) async throws -> Result {
        try await call(method, params: try JSONValue(encoding: params)).decode(type)
    }

    func call<Result: Decodable>(_ method: RPCMethod, as type: Result.Type) async throws -> Result {
        try await call(method, params: nil).decode(type)
    }
}

/// The daemon of this BrowserHub home over `daemon.sock`, one connection per request as the TUI does. The
/// bridge never starts a daemon: without one there is no session to hand off.
struct RemoteDaemonClientLink: RemoteDaemonLink {
    let client: DaemonClient

    static func make(environment: [String: String]) throws(ABError) -> Self {
        let paths = try AppPaths.resolve(environment: environment, userHome: CurrentProcess.userHomeDirectory)
        guard let executable = CurrentProcess.executablePath() else {
            throw ABError(.daemonUnreachable, "cannot determine the path of this executable")
        }
        let configuration = DaemonClientConfiguration(
            paths: paths, daemonExecutable: executable, environment: environment)
        return Self(client: DaemonClient(configuration: configuration, group: .singleton))
    }

    func call(_ method: RPCMethod, params: JSONValue?) async throws -> JSONValue {
        let result = try await client.withConnection(autoStart: false) { connection throws(ABError) in
            if let params {
                return try await connection.call(method, params: params, as: JSONValue.self)
            }
            return try await connection.call(method, as: JSONValue.self)
        }
        guard let result else {
            throw ABError(.daemonUnreachable, "the BrowserHub daemon is not running", hint: "start a session first")
        }
        return result
    }
}
