import ABCore
import ABTUI
import ArgumentParser
import Foundation
import TerminalDriver
import TerminalUI

/// `agent-browser tui`: interactive terminal interface for watching or taking over a browser session.
struct TUICommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tui",
        abstract: "Open the interactive terminal UI for a browser session."
    )

    @OptionGroup var options: GlobalOptions

    mutating func run() async throws {
        do {
            let context = try CommandContext.make()
            _ = try options.sessionID(environment: context.environment)
            await Task.yield()
        } catch {
            FileHandle.standardError.write(Data("error: \(error.message) [\(error.code.rawValue)]\n".utf8))
            throw CommandExit(code: error.code.exitCode)
        }
        FileHandle.standardError.write(Data("error: interactive TUI is not yet wired\n".utf8))
        throw CommandExit(code: ABCore.ExitCode.actionFailed)
    }
}
