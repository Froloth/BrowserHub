import ABCore
import ABMCP
import ABSystem
import ArgumentParser

/// `froloth-browser mcp`: a Model Context Protocol server on stdio whose tools are the catalog's commands.
struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve every command as a Model Context Protocol tool over stdin and stdout.",
        discussion: """
            Reads newline-delimited JSON-RPC 2.0 from stdin and writes one reply per line to stdout; \
            diagnostics go to stderr. Tools drive the same daemon as the CLI and start it when needed.
            """
    )

    mutating func run() async throws {
        let context: CommandContext
        do {
            context = try CommandContext.make()
        } catch {
            MCPStdio.log("\(error.message) [\(error.code.rawValue)]")
            throw CommandExit(code: error.code.exitCode)
        }
        let server = MCPServer(
            backend: DaemonBackend(client: context.client), info: MCPServerInfo(version: BuildIdentity.version))
        await MCPStdio.serve(server, input: MCPStdio.standardInputChunks(), output: StandardOutputSink())
    }
}
