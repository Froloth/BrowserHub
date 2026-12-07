import ABClient
import ABCore
import ABProtocol
import ArgumentParser

struct TabCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tab",
        abstract: "Manage browser tabs in a session.",
        subcommands: [List.self, New.self, Switch.self, Close.self]
    )

    struct List: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .tabList).summary)
        static let commandName = "tab list"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.tabList, params: TabListParams(session: session), as: TabListResult.self)
            }
            let text = result.tabs.map(Self.describe).joined(separator: "\n")
            return try CommandOutput(result, text: text.isEmpty ? "no tabs" : text)
        }

        private static func describe(_ tab: TabInfo) -> String {
            let marker = tab.active ? "*" : " "
            let title = tab.title.isEmpty ? "" : " \"\(tab.title)\""
            let opener = tab.opener.map { " opener=\($0)" } ?? ""
            return "\(marker) \(tab.id) \(tab.url)\(title)\(opener)"
        }
    }

    struct New: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .tabNew).summary)
        static let commandName = "tab new"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "Optional URL to open (http, https, or about:blank).")
        var url: String?

        @Option(name: .long, help: "Timeout in milliseconds.")
        var timeoutMs: Int?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let parsedURL = try url.map { raw throws(ABError) in try PageURL(parsing: raw) }
            let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .tabNew,
                    params: TabNewParams(session: session, url: parsedURL, timeoutMs: validatedTimeout),
                    as: TabNewResult.self
                )
            }
            let title = result.tab.title.isEmpty ? "" : " \"\(result.tab.title)\""
            let text = "opened \(result.tab.id) gen=\(result.generation) \(result.tab.url)\(title)"
            return try CommandOutput(result, text: text)
        }
    }

    struct Switch: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .tabSwitch).summary)
        static let commandName = "tab switch"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "Target tab identifier, such as t1 or t2.")
        var tab: String

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let parsedTab = try TabID(parsing: tab)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .tabSwitch,
                    params: TabSwitchParams(session: session, tab: parsedTab),
                    as: TabSwitchResult.self
                )
            }
            let title = result.tab.title.isEmpty ? "" : " \"\(result.tab.title)\""
            return try CommandOutput(result, text: "active \(result.tab.id) \(result.tab.url)\(title)")
        }
    }

    struct Close: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .tabClose).summary)
        static let commandName = "tab close"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "Optional tab identifier to close. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let parsedTab = try CLIValidation.tabID(tab)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .tabClose,
                    params: TabCloseParams(session: session, tab: parsedTab),
                    as: TabCloseResult.self
                )
            }
            return try CommandOutput(result, text: "closed \(result.closedTab) active=\(result.activeTab)")
        }
    }
}
