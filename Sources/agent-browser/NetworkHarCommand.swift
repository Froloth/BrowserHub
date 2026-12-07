import ABCore
import ABProtocol
import ArgumentParser

/// `network har`: implemented in M4.1.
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
            _ = (context, tab, path, showSensitive)
            await Task.yield()
            throw ABError(.internalError, "network har is not implemented")
        }
    }
}
