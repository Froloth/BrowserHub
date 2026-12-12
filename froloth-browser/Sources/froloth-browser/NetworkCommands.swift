import ABClient
import ABCore
import ABProtocol
import ArgumentParser

struct NetworkCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "network",
        abstract: "Inspect the network requests of a tab. Credential headers stay redacted unless asked for.",
        subcommands: [List.self, Clear.self, Har.self]
    )

    struct List: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .networkList).summary)
        static let commandName = "network list"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Keep only this HTTP status.")
        var status: Int?

        @Option(name: .long, help: "Keep only URLs that contain this text.")
        var url: String?

        @Option(name: .long, help: "Keep only the newest records, from 1 to 500.")
        var limit: Int?

        @Flag(name: .long, help: "Show Authorization, Cookie, Set-Cookie, and API key headers instead of [REDACTED].")
        var showSensitive = false

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            var params = NetworkListParams(
                session: session, tab: try CLIValidation.tabID(tab),
                filter: NetworkFilter(status: status, urlContains: url, limit: try CLIValidation.listLimit(limit)))
            params.showSensitive = showSensitive ? true : nil
            let request = params
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.networkList, params: request, as: NetworkListResult.self)
            }
            let lines = result.records.map(Self.describe)
            return try CommandOutput(result, text: lines.isEmpty ? "no requests" : lines.joined(separator: "\n"))
        }

        private static func describe(_ record: NetworkRecord) -> String {
            let state = record.status.map(String.init) ?? (record.finished ? "failed" : "pending")
            var line = "\(state) \(record.method) \(record.url)"
            if let type = record.resourceType { line += " \(type)" }
            if let error = record.errorText { line += " \(error)" }
            return line
        }
    }

    struct Clear: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .networkClear).summary)
        static let commandName = "network clear"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            try await CLIValidation.clear(.networkClear, tab: tab, options: options, context: context, noun: "requests")
        }
    }
}

struct ConsoleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "console",
        abstract: "Inspect the console messages and uncaught exceptions of a tab.",
        subcommands: [List.self, Clear.self]
    )

    struct List: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .consoleList).summary)
        static let commandName = "console list"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Keep only this level: debug, log, info, warning, or error.")
        var level: String?

        @Option(name: .long, help: "Keep only the newest entries, from 1 to 500.")
        var limit: Int?

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = ConsoleListParams(
                session: session, tab: try CLIValidation.tabID(tab),
                level: try level.map { raw throws(ABError) in try ConsoleLevel(parsing: raw) },
                limit: try CLIValidation.listLimit(limit))
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.consoleList, params: params, as: ConsoleListResult.self)
            }
            let lines = result.entries.map { entry in
                var line = "[\(entry.level.rawValue)] \(entry.text)"
                if let url = entry.url {
                    line += " (\(url)\(entry.lineNumber.map { ":\($0 + 1)" } ?? ""))"
                }
                return line
            }
            let text = lines.isEmpty ? "no console messages" : lines.joined(separator: "\n")
            return try CommandOutput(result, text: text)
        }
    }

    struct Clear: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .consoleClear).summary)
        static let commandName = "console clear"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            try await CLIValidation.clear(
                .consoleClear, tab: tab, options: options, context: context, noun: "console messages")
        }
    }
}

extension CLIValidation {
    static func listLimit(_ value: Int?) throws(ABError) -> Int? {
        guard let value else { return nil }
        guard (1...500).contains(value) else {
            throw ABError(.invalidArguments, "limit must be between 1 and 500")
        }
        return value
    }

    /// Runs a command that takes only a tab and answers with `TelemetryClearResult`.
    static func clear(
        _ method: RPCMethod,
        tab: String?,
        options: GlobalOptions,
        context: CommandContext,
        noun: String
    ) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let params = PageTabParams(session: session, tab: try tabID(tab))
        let result = try await withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(method, params: params, as: TelemetryClearResult.self)
        }
        return try CommandOutput(result, text: "removed \(result.cleared) \(noun) from \(result.tab)")
    }
}
