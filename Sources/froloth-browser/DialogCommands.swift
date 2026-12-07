import ABClient
import ABCore
import ABProtocol
import ArgumentParser

struct DialogCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "dialog",
        abstract: "Inspect and answer JavaScript dialogs (alert, confirm, prompt, beforeunload).",
        subcommands: [Status.self, Accept.self, Dismiss.self]
    )

    struct Status: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .dialogStatus).summary)
        static let commandName = "dialog status"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let parsedTab = try CLIValidation.tabID(tab)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .dialogStatus, params: DialogParams(session: session, tab: parsedTab), as: DialogStatusResult.self)
            }
            guard let dialog = result.dialog else {
                return try CommandOutput(result, text: "no dialog in \(result.tab)")
            }
            return try CommandOutput(result, text: "\(result.tab) \(DialogCommand.describe(dialog))")
        }
    }

    struct Accept: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .dialogAccept).summary)
        static let commandName = "dialog accept"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Answer to a prompt() dialog.")
        var text: String?

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        @Option(name: .long, help: "Timeout in milliseconds.")
        var timeoutMs: Int?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let parsedTab = try CLIValidation.tabID(tab)
            let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .dialogAccept,
                    params: DialogAcceptParams(
                        session: session, tab: parsedTab, text: text, timeoutMs: validatedTimeout),
                    as: DialogHandleResult.self)
            }
            return try CommandOutput(result, text: DialogCommand.handledText(result))
        }
    }

    struct Dismiss: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .dialogDismiss).summary)
        static let commandName = "dialog dismiss"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let parsedTab = try CLIValidation.tabID(tab)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .dialogDismiss, params: DialogParams(session: session, tab: parsedTab), as: DialogHandleResult.self)
            }
            return try CommandOutput(result, text: DialogCommand.handledText(result))
        }
    }

    static func describe(_ dialog: PendingDialog) -> String {
        var line = "\(dialog.kind.rawValue) \"\(dialog.message)\""
        if let defaultPrompt = dialog.defaultPrompt {
            line += " default=\"\(defaultPrompt)\""
        }
        return line + " \(dialog.url)"
    }

    static func handledText(_ result: DialogHandleResult) -> String {
        let verb = result.accepted ? "accepted" : "dismissed"
        return "\(verb) \(result.handled.kind.rawValue) gen=\(result.generation) \(result.url)"
            + CLIValidation.dialogText(result.dialog)
    }
}
