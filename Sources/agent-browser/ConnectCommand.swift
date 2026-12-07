// Compiled once `RPCMethod.sessionConnect` exists; see `SessionConnectParams` in ABProtocol.
#if AB_CONNECT_RPC
import ABClient
import ABCore
import ABProtocol
import ArgumentParser

/// `agent-browser connect <endpoint>`: attach the session to a browser started elsewhere.
struct ConnectCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: CommandCatalog.descriptor(for: .sessionConnect).summary,
        discussion: """
            Start the browser yourself with --remote-debugging-port=<port>, then pass \
            ws://127.0.0.1:<port>/devtools/browser/<id>, http://127.0.0.1:<port>, or 127.0.0.1:<port>. \
            Only loopback endpoints are accepted. Closing the session disconnects and leaves the browser running.
            """
    )
    static let commandName = "connect"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "DevTools endpoint of the running browser.")
    var endpoint: String

    @Option(
        name: .customLong("allow-domain"),
        help: "Host the session may open (example.com or *.example.com). Repeatable; others are blocked.")
    var allowDomains: [String] = []

    @Option(
        name: .customLong("deny-domain"),
        help: "Host the session may never open. Repeatable; deny rules win over allow rules.")
    var denyDomains: [String] = []

    @Flag(name: .long, help: "Block eval and wait --fn page scripts.")
    var noEval = false

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let id = try options.sessionID(environment: context.environment)
        let flags = PolicyConfig(allowDomains: allowDomains, denyDomains: denyDomains, allowEval: !noEval)
        let policy = try PolicyConfig.fromEnvironment(context.environment).merging(flags)
        _ = try PolicyEngine(policy)
        let params = SessionConnectParams(session: id, endpoint: endpoint, policy: policy)
        let result = try await context.daemon(autoStart: true) { connection throws(ABError) in
            try await connection.call(.sessionConnect, params: params, as: SessionOpenResult.self)
        }
        return try CommandOutput(result, text: "connected \(describe(result.session))")
    }
}
#endif
