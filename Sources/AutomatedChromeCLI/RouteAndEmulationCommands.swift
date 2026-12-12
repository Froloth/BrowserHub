import ABClient
import ABCore
import ABProtocol
import ArgumentParser

struct RouteCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "route",
        abstract: "Block, mock, or let through the requests of a tab whose URL matches a glob.",
        subcommands: [Add.self, List.self, Remove.self, Clear.self]
    )

    struct Add: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .routeAdd).summary)
        static let commandName = "route add"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "URL glob; * matches any text, the rest matches itself (for example */api/*).")
        var pattern: String

        @Option(name: .long, help: "What to do: block, mock, or continue.")
        var action: String

        @Option(name: .long, help: "Mock response status (default 200).")
        var status: Int?

        @Option(name: .long, help: "Mock response body.")
        var body: String?

        @Option(name: .long, help: "Mock response content type (default text/plain; charset=utf-8).")
        var contentType: String?

        @Option(name: .customLong("header"), help: "Mock response header as Name:Value. Repeatable.")
        var headers: [String] = []

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            var params = RouteAddParams(
                session: session, tab: try CLIValidation.tabID(tab), pattern: try RoutePattern(parsing: pattern),
                action: .continue)
            params.action = action
            params.status = status
            params.body = body
            params.contentType = contentType
            params.headers = headers.isEmpty ? nil : headers
            _ = try params.routeAction()
            let request = params
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.routeAdd, params: request, as: RouteListResult.self)
            }
            let added = result.changed.map(RouteCommand.describe) ?? ""
            return try CommandOutput(result, text: "added \(added)")
        }
    }

    struct List: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .routeList).summary)
        static let commandName = "route list"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = PageTabParams(session: session, tab: try CLIValidation.tabID(tab))
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.routeList, params: params, as: RouteListResult.self)
            }
            let lines = result.routes.map(RouteCommand.describe)
            return try CommandOutput(result, text: lines.isEmpty ? "no routes" : lines.joined(separator: "\n"))
        }
    }

    struct Remove: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .routeRemove).summary)
        static let commandName = "route remove"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "Rule id, such as r1.")
        var id: String

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = RouteRemoveParams(session: session, tab: try CLIValidation.tabID(tab), id: id)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.routeRemove, params: params, as: RouteListResult.self)
            }
            return try CommandOutput(result, text: "removed \(result.changed.map(RouteCommand.describe) ?? id)")
        }
    }

    struct Clear: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .routeClear).summary)
        static let commandName = "route clear"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            try await CLIValidation.clear(.routeClear, tab: tab, options: options, context: context, noun: "routes")
        }
    }

    static func describe(_ rule: RouteRule) -> String {
        var line = "\(rule.id) \(rule.action.name) \(rule.pattern)"
        if case .mock(let response) = rule.action {
            line += " status=\(response.status)"
        }
        return line + " hits=\(rule.hits)"
    }
}

struct EmulateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "emulate",
        abstract: "Override the viewport or user agent of a tab.",
        subcommands: [Viewport.self, UserAgent.self, Reset.self]
    )

    struct Viewport: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .emulateViewport).summary)
        static let commandName = "emulate viewport"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "Width in CSS pixels.")
        var width: Int

        @Argument(help: "Height in CSS pixels.")
        var height: Int

        @Option(name: .long, help: "Device scale factor (default 1).")
        var scale: Double?

        @Flag(name: .long, help: "Emulate a mobile device.")
        var mobile = false

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let viewport = try ViewportOverride(
                width: width, height: height, deviceScaleFactor: scale ?? 1, mobile: mobile)
            let params = EmulateViewportParams(session: session, tab: try CLIValidation.tabID(tab), viewport: viewport)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.emulateViewport, params: params, as: EmulationResult.self)
            }
            var text = "viewport \(width)x\(height) scale=\(viewport.deviceScaleFactor)"
            if mobile { text += " mobile" }
            return try CommandOutput(result, text: text + " on \(result.tab)")
        }
    }

    struct UserAgent: ABCommand {
        static let configuration = CommandConfiguration(
            commandName: "ua", abstract: CommandCatalog.descriptor(for: .emulateUserAgent).summary)
        static let commandName = "emulate ua"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "User agent string.")
        var userAgent: String

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            try EmulationState.validateUserAgent(userAgent)
            let params = EmulateUserAgentParams(
                session: session, tab: try CLIValidation.tabID(tab), userAgent: userAgent)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.emulateUserAgent, params: params, as: EmulationResult.self)
            }
            return try CommandOutput(result, text: "user agent set on \(result.tab)")
        }
    }

    struct Reset: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .emulateReset).summary)
        static let commandName = "emulate reset"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            try await CLIValidation.clear(
                .emulateReset, tab: tab, options: options, context: context, noun: "overrides")
        }
    }
}
