import ABClient
import ABCore
import ABProtocol
import ABSystem
import ArgumentParser
import Foundation
import NIOPosix

/// What a command hands back for printing.
struct CommandOutput {
    var data: JSONValue
    var text: String
    /// True when the command already wrote its output to stdout (NDJSON event lines), so nothing more is printed.
    var streamed = false

    init(_ data: some Encodable, text: String) throws(ABError) {
        do {
            self.data = try JSONValue(encoding: data)
        } catch {
            throw ABError(.internalError, "cannot encode the command result")
        }
        self.text = text
    }

    /// The output of a command that wrote stdout itself.
    static func streamed(_ data: some Encodable) throws(ABError) -> Self {
        var output = try Self(data, text: "")
        output.streamed = true
        return output
    }
}

/// A command that talks to the daemon and reports through the shared output contract.
protocol ABCommand: AsyncParsableCommand {
    static var commandName: String { get }
    var options: GlobalOptions { get }
    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput
}

extension ABCommand {
    /// Runs the command, prints its output, and returns the process exit code.
    func runReturningExitCode() async -> ABCore.ExitCode {
        do {
            let output = try await execute(try CommandContext.make())
            if output.streamed {
                // Already on stdout.
            } else if options.json {
                printJSON(CLIEnvelope(command: Self.commandName, data: output.data))
            } else if output.text.hasSuffix("\n") {
                print(output.text, terminator: "")
            } else {
                print(output.text)
            }
            return .success
        } catch {
            if options.json {
                printJSON(CLIEnvelope(command: Self.commandName, error: error))
            } else {
                var message = "error: \(error.message) [\(error.code.rawValue)]"
                if let hint = error.hint { message += "\nhint: \(hint)" }
                FileHandle.standardError.write(Data((message + "\n").utf8))
            }
            return error.code.exitCode
        }
    }

    // The exit code is carried by an `ExitCode` error so ArgumentParser's own `main` is not needed.
    mutating func run() async throws {
        throw CommandExit(code: await runReturningExitCode())
    }

    private func printJSON(_ envelope: CLIEnvelope) {
        // Encoding a value built from Codable DTOs does not fail; an empty object keeps the contract if it ever does.
        let bytes = (try? JSONCoding.encode(envelope)) ?? Array("{}".utf8)
        print(String(bytes: bytes, encoding: .utf8) ?? "{}")
    }
}

struct CommandExit: Error {
    var code: ABCore.ExitCode
}

struct CommandContext {
    var environment: [String: String]
    var client: DaemonClient

    static func make() throws(ABError) -> Self {
        let processEnvironment = CurrentProcess.environment
        let paths = try AppPaths.resolve(environment: processEnvironment, userHome: CurrentProcess.userHomeDirectory)
        guard let executable = CurrentProcess.executablePath() else {
            throw ABError(.daemonUnreachable, "cannot determine the path of this executable")
        }
        // The daemon is `browserctl daemon`: this very executable. PATH is never searched.
        let daemonExecutable = executable
        return Self(
            environment: processEnvironment,
            client: DaemonClient(
                configuration: DaemonClientConfiguration(
                    paths: paths, daemonExecutable: daemonExecutable, environment: processEnvironment),
                group: MultiThreadedEventLoopGroup(numberOfThreads: 1)
            )
        )
    }

    /// Runs `body` against the daemon, starting it when needed.
    func daemon<Result: Sendable>(
        autoStart: Bool,
        _ body: (DaemonConnection) async throws(ABError) -> Result
    ) async throws(ABError) -> Result {
        guard let result = try await client.withConnection(autoStart: autoStart, body) else {
            throw ABError(.daemonUnreachable, "the daemon is not running")
        }
        return result
    }

    /// Runs `body` only when a daemon is already running. Returns nil otherwise.
    func daemonIfRunning<Result: Sendable>(
        _ body: (DaemonConnection) async throws(ABError) -> Result
    ) async throws(ABError) -> Result? {
        try await client.withConnection(autoStart: false, body)
    }
}

/// The automated Chrome commands at the top level of `browserctl` (BH-7.4b): every command that is not BrowserHub's
/// own (`browser`, `--batch`, `mcp`, `status`, `daemon`). Their exit codes are the table in `ABCore.ExitCode`.
public enum AutomatedChromeCLI {
    /// The commands' help, for `browserctl --help`.
    public static var help: String { Root.helpMessage() }

    /// Parses `arguments` (without the program name), runs the command, and exits with its code.
    public static func run(_ arguments: [String]) async -> Never {
        do {
            var command = try Root.parseAsRoot(arguments)
            if var asyncCommand = command as? any AsyncParsableCommand {
                try await asyncCommand.run()
            } else {
                try command.run()
            }
            exit(ABCore.ExitCode.success.rawValue)
        } catch let exitRequest as CommandExit {
            exit(exitRequest.code.rawValue)
        } catch {
            // Help and version requests exit 0; every parse or validation failure is a usage error.
            let isSuccess = Root.exitCode(for: error) == ArgumentParser.ExitCode.success
            let message = Root.fullMessage(for: error)
            if isSuccess {
                print(message)
                exit(ABCore.ExitCode.success.rawValue)
            }
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(ABCore.ExitCode.usage.rawValue)
        }
    }
}
