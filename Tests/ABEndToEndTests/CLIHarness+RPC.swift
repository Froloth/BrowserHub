import ABClient
import ABCore
import ABProtocol
import Foundation
import NIOPosix
import Testing

extension CLI {
    /// Sends one JSON-RPC request to this home's daemon, starting it when needed: the result, or the error as JSON.
    /// It stands in for the tools of the retired `froloth-browser mcp` that have no command (BH-7.4b).
    func rpc(_ method: RPCMethod, _ params: JSONValue) async throws -> JSONValue {
        let environment = buildEnvironment()
        let client = DaemonClient(
            configuration: DaemonClientConfiguration(
                paths: try AppPaths.resolve(environment: environment, userHome: NSHomeDirectory()),
                daemonExecutable: Self.productsDirectory.appendingPathComponent("browserctl").path,
                environment: environment),
            group: .singleton)
        let result: JSONValue?
        do {
            result = try await client.withConnection(autoStart: true) { connection throws(ABError) in
                try await connection.call(method, params: params, as: JSONValue.self)
            }
        } catch {
            return try JSONValue(encoding: error)
        }
        return try #require(result)
    }
}
