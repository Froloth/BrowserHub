import ABClient
import ABCore
import ABProtocol
import ArgumentParser

struct CookieCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cookie",
        abstract: "List, set, and delete browser cookies. Values stay redacted unless asked for.",
        subcommands: [List.self, Set.self, Delete.self, Clear.self]
    )

    struct List: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .cookieList).summary)
        static let commandName = "cookie list"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Keep only cookies of this host and its subdomains.")
        var domain: String?

        @Flag(name: .long, help: "Show cookie values instead of [REDACTED].")
        var showValues = false

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = CookieListParams(
                session: session, tab: try CLIValidation.tabID(tab), domain: domain,
                showValues: showValues ? true : nil)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.cookieList, params: params, as: CookieListResult.self)
            }
            let lines = result.cookies.map(Self.describe)
            return try CommandOutput(result, text: lines.isEmpty ? "no cookies" : lines.joined(separator: "\n"))
        }

        private static func describe(_ cookie: CookieRecord) -> String {
            var line = "\(cookie.name)=\(cookie.value) domain=\(cookie.domain) path=\(cookie.path)"
            if cookie.secure { line += " secure" }
            if cookie.httpOnly { line += " httpOnly" }
            if let sameSite = cookie.sameSite { line += " sameSite=\(sameSite.rawValue)" }
            line += cookie.expires.map { " expires=\(Int($0))" } ?? " session"
            return line
        }
    }

    struct Set: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .cookieSet).summary)
        static let commandName = "cookie set"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "Cookie name.")
        var name: String

        @Argument(help: "Cookie value.")
        var value: String

        @OptionGroup var scope: CookieScopeOptions

        @Flag(name: .long, help: "Send only over HTTPS.")
        var secure = false

        @Flag(name: .long, help: "Hide the cookie from page scripts.")
        var httpOnly = false

        @Option(name: .long, help: "SameSite: Strict, Lax, or None.")
        var sameSite: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            try CookieRecord.validate(name: name, value: value)
            var params = CookieSetParams(
                session: session, tab: try CLIValidation.tabID(scope.tab), name: name, value: Redacted(value))
            params.url = scope.url
            params.domain = scope.domain
            params.path = scope.path
            params.secure = secure ? true : nil
            params.httpOnly = httpOnly ? true : nil
            params.sameSite = try sameSite.map { raw throws(ABError) in try SameSitePolicy(parsing: raw) }
            let request = params
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.cookieSet, params: request, as: CookieChangeResult.self)
            }
            return try CommandOutput(result, text: "set cookie \(name)")
        }
    }

    struct Delete: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .cookieDelete).summary)
        static let commandName = "cookie delete"
        @OptionGroup var options: GlobalOptions

        @Argument(help: "Cookie name.")
        var name: String

        @OptionGroup var scope: CookieScopeOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = CookieDeleteParams(
                session: session, tab: try CLIValidation.tabID(scope.tab), name: name, url: scope.url,
                domain: scope.domain, path: scope.path)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.cookieDelete, params: params, as: CookieChangeResult.self)
            }
            return try CommandOutput(result, text: "deleted cookie \(name)")
        }
    }

    struct Clear: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .cookieClear).summary)
        static let commandName = "cookie clear"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = PageTabParams(session: session, tab: try CLIValidation.tabID(tab))
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.cookieClear, params: params, as: CookieChangeResult.self)
            }
            return try CommandOutput(result, text: "cleared cookies")
        }
    }
}

/// Where a cookie applies, shared by `cookie set` and `cookie delete`.
struct CookieScopeOptions: ParsableArguments {
    @Option(name: .long, help: "URL the cookie belongs to. Defaults to the tab's URL.")
    var url: String?

    @Option(name: .long, help: "Cookie domain, instead of a URL.")
    var domain: String?

    @Option(name: .long, help: "Cookie path.")
    var path: String?

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?
}

struct StorageCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "storage",
        abstract: "Read and write localStorage (or sessionStorage) of the tab's origin.",
        subcommands: [List.self, Get.self, Set.self, Delete.self, Clear.self]
    )

    struct List: StorageSubcommand {
        static let method = RPCMethod.storageList
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: method).summary)
        static let commandName = "storage list"
        @OptionGroup var options: GlobalOptions
        @OptionGroup var storage: StorageOptions
        var key: String? { nil }
        var value: String? { nil }
    }

    struct Get: StorageSubcommand {
        static let method = RPCMethod.storageGet
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: method).summary)
        static let commandName = "storage get"
        @OptionGroup var options: GlobalOptions
        @Argument(help: ArgumentHelp("Storage key.", valueName: "key")) var keyArgument: String
        @OptionGroup var storage: StorageOptions
        var key: String? { keyArgument }
        var value: String? { nil }
    }

    struct Set: StorageSubcommand {
        static let method = RPCMethod.storageSet
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: method).summary)
        static let commandName = "storage set"
        @OptionGroup var options: GlobalOptions
        @Argument(help: ArgumentHelp("Storage key.", valueName: "key")) var keyArgument: String
        @Argument(help: ArgumentHelp("Value to store.", valueName: "value")) var valueArgument: String
        @OptionGroup var storage: StorageOptions
        var key: String? { keyArgument }
        var value: String? { valueArgument }
    }

    struct Delete: StorageSubcommand {
        static let method = RPCMethod.storageDelete
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: method).summary)
        static let commandName = "storage delete"
        @OptionGroup var options: GlobalOptions
        @Argument(help: ArgumentHelp("Storage key.", valueName: "key")) var keyArgument: String
        @OptionGroup var storage: StorageOptions
        var key: String? { keyArgument }
        var value: String? { nil }
    }

    struct Clear: StorageSubcommand {
        static let method = RPCMethod.storageClear
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: method).summary)
        static let commandName = "storage clear"
        @OptionGroup var options: GlobalOptions
        @OptionGroup var storage: StorageOptions
        var key: String? { nil }
        var value: String? { nil }
    }
}

struct StorageOptions: ParsableArguments {
    @Flag(name: .long, help: "Use sessionStorage instead of localStorage.")
    var sessionStorage = false

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?
}

/// One `storage` subcommand: the method, its key and value, and the shared output.
protocol StorageSubcommand: ABCommand {
    static var method: RPCMethod { get }
    var storage: StorageOptions { get }
    var key: String? { get }
    var value: String? { get }
}

extension StorageSubcommand {
    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let params = StorageParams(
            session: session, tab: try CLIValidation.tabID(storage.tab),
            sessionStorage: storage.sessionStorage ? true : nil, key: key, value: value.map(Redacted.init))
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(Self.method, params: params, as: StorageResult.self)
        }
        return try CommandOutput(result, text: Self.text(result))
    }

    private static func text(_ result: StorageResult) -> String {
        let area = result.scope == .session ? "sessionStorage" : "localStorage"
        switch method {
        case .storageList:
            let entries = result.entries ?? []
            guard !entries.isEmpty else { return "no entries in \(area) of \(result.origin)" }
            return entries.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        case .storageGet:
            return result.value ?? ""
        case .storageSet:
            return "set \(result.key ?? "") in \(area) of \(result.origin)"
        default:
            return "removed \(result.removed ?? 0) from \(area) of \(result.origin)"
        }
    }
}
