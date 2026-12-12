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

    @OptionGroup var target: NavigationTarget

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(target.tab)
        let parsedURL = try PageURL(parsing: url)
        let validatedTimeout = try CLIValidation.timeoutMs(target.timeoutMs)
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

/// The tab and timeout options of the navigation commands.
struct NavigationTarget: ParsableArguments {
    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?
}

/// `back`, `forward` and `reload`: one history call on a session that is already open.
protocol HistoryCommand: ABCommand {
    static var method: RPCMethod { get }
    var options: GlobalOptions { get }
    var target: NavigationTarget { get }
}

extension HistoryCommand {
    static var configuration: CommandConfiguration {
        CommandConfiguration(commandName: commandName, abstract: CommandCatalog.descriptor(for: method).summary)
    }

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(target.tab)
        let validatedTimeout = try CLIValidation.timeoutMs(target.timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                Self.method, params: PageHistoryParams(session: session, tab: parsedTab, timeoutMs: validatedTimeout),
                as: PageNavigationResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.navigationText(result))
    }
}

struct BackCommand: HistoryCommand {
    static let commandName = "back"
    static let method = RPCMethod.pageBack
    @OptionGroup var options: GlobalOptions
    @OptionGroup var target: NavigationTarget
}

struct ForwardCommand: HistoryCommand {
    static let commandName = "forward"
    static let method = RPCMethod.pageForward
    @OptionGroup var options: GlobalOptions
    @OptionGroup var target: NavigationTarget
}

struct ReloadCommand: HistoryCommand {
    static let commandName = "reload"
    static let method = RPCMethod.pageReload
    @OptionGroup var options: GlobalOptions
    @OptionGroup var target: NavigationTarget
}
