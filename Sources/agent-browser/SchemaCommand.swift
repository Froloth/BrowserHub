import ABCore
import ArgumentParser

/// `agent-browser schema`: implemented in M4.3.
struct SchemaCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "schema",
        abstract: "Emit the canonical CLI and MCP schema JSON document."
    )
    static let commandName = "schema"
    @OptionGroup var options: GlobalOptions

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        _ = context
        await Task.yield()
        throw ABError(.internalError, "schema is not implemented")
    }
}
