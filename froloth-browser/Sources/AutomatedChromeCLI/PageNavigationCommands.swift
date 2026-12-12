import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

struct OpenCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "open",
        abstract: CommandCatalog.descriptor(for: .pageOpen).summary
    )
    static let commandName = "open"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "URL to open (http, https, or about:blank).")
    var url: String

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let parsedURL = try PageURL(parsing: url)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        // A policy from the environment applies when this command starts the session.
        let policy = try PolicyConfig.fromEnvironment(context.environment)
        _ = try PolicyEngine(policy)
        let result = try await context.daemon(autoStart: true) { connection throws(ABError) in
            if !policy.isPermissive {
                _ = try await connection.call(
                    .sessionOpen, params: SessionOpenParams(session: session, policy: policy),
                    as: SessionOpenResult.self)
            }
            return try await connection.call(
                .pageOpen,
                params: PageOpenParams(session: session, tab: parsedTab, url: parsedURL, timeoutMs: validatedTimeout),
                as: PageNavigationResult.self
            )
        }
        return try CommandOutput(result, text: CLIValidation.navigationText(result))
    }
}

struct BackCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "back",
        abstract: CommandCatalog.descriptor(for: .pageBack).summary
    )
    static let commandName = "back"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageBack, params: PageHistoryParams(session: session, tab: parsedTab, timeoutMs: validatedTimeout),
                as: PageNavigationResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.navigationText(result))
    }
}

struct ForwardCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "forward",
        abstract: CommandCatalog.descriptor(for: .pageForward).summary
    )
    static let commandName = "forward"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageForward, params: PageHistoryParams(session: session, tab: parsedTab, timeoutMs: validatedTimeout),
                as: PageNavigationResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.navigationText(result))
    }
}

struct ReloadCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "reload",
        abstract: CommandCatalog.descriptor(for: .pageReload).summary
    )
    static let commandName = "reload"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageReload, params: PageHistoryParams(session: session, tab: parsedTab, timeoutMs: validatedTimeout),
                as: PageNavigationResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.navigationText(result))
    }
}
