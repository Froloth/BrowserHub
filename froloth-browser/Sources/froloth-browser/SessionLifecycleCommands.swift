import ABClient
import ABCore
import ABProtocol
import ArgumentParser

/// The browser mode `session resume` and `session relaunch` end in.
enum BrowserModeFlag: String, EnumerableFlag {
    case headed
    case headless

    static func help(for value: Self) -> ArgumentHelp? {
        switch value {
        case .headed: "Show the browser window."
        case .headless: "Run the browser without a window."
        }
    }

    static func headless(_ mode: Self?) -> Bool? {
        mode.map { $0 == .headless }
    }
}

extension SessionCommand {
    struct Resume: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .sessionResume).summary)
        static let commandName = "session resume"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "The session to resume. Defaults to --session.")
        var id: String?

        @Flag(help: "Browser mode. Defaults to the recorded mode.")
        var mode: BrowserModeFlag?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let target: SessionID
            if let id {
                target = try SessionID(id)
            } else {
                target = try options.sessionID(environment: context.environment)
            }
            let params = SessionModeParams(session: target, headless: BrowserModeFlag.headless(mode))
            let result = try await context.daemon(autoStart: true) { connection throws(ABError) in
                try await connection.call(.sessionResume, params: params, as: SessionRestoreResult.self)
            }
            let verb = result.restored ? "resumed" : "already running"
            return try CommandOutput(result, text: SessionCommand.restoredText(verb, result))
        }
    }

    struct Relaunch: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .sessionRelaunch).summary)
        static let commandName = "session relaunch"
        @OptionGroup var options: GlobalOptions

        @Flag(help: "Browser mode. Defaults to the current mode.")
        var mode: BrowserModeFlag?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = SessionModeParams(session: session, headless: BrowserModeFlag.headless(mode))
            let relaunched = try await context.daemonIfRunning { connection throws(ABError) in
                try await connection.call(.sessionRelaunch, params: params, as: SessionRestoreResult.self)
            }
            guard let result = relaunched else {
                throw ABError(
                    .sessionNotFound, "no session named \(session)", hint: "run `froloth-browser session list`",
                    details: ["session": .string(session.rawValue)])
            }
            return try CommandOutput(result, text: SessionCommand.restoredText("relaunched", result))
        }
    }

    static func restoredText(_ verb: String, _ result: SessionRestoreResult) -> String {
        var lines = ["\(verb) \(describe(result.session))" + detectableNote(result.session)]
        if let cookies = result.cookies {
            lines.append("\(cookies) cookie(s) carried over")
        }
        for tab in result.tabs {
            lines.append("\(tab.active ? "*" : " ") \(tab.id) \(tab.url)")
        }
        lines += result.skipped.map { "skipped \($0)" }
        return lines.joined(separator: "\n")
    }
}
