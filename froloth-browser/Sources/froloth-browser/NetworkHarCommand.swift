import ABClient
import ABCore
import ABProtocol
import ArgumentParser

/// `network har`: writes the recorded requests of a tab as a HAR 1.2 file.
extension NetworkCommand {
    struct Har: ABCommand {
        static let configuration = CommandConfiguration(
            commandName: "har",
            abstract: CommandCatalog.descriptor(for: .networkHar).summary
        )
        static let commandName = "network har"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        @Option(name: .long, help: "Output HAR 1.2 file path.")
        var path: String?

        @Flag(name: .long, help: "Include credential headers and cookies instead of [REDACTED].")
        var showSensitive = false

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = NetworkHarParams(
                session: session, tab: try CLIValidation.tabID(tab),
                path: try path.map { path throws(ABError) in try CLIPaths.absolute(path, purpose: "HAR output") },
                showSensitive: showSensitive ? true : nil)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.networkHar, params: params, as: NetworkHarResult.self)
            }
            let redaction = result.sensitiveShown ? "sensitive values shown" : "credentials redacted"
            return try CommandOutput(
                result, text: "wrote \(result.entries) request(s) of \(result.tab) to \(result.path) (\(redaction))")
        }
    }
}
