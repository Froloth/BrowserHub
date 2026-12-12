import ABClient
import ABCore
import ABProtocol
import ABSystem
import ArgumentParser

struct GlobalOptions: ParsableArguments {
    @Option(name: .long, help: "Session name. Defaults to $FROLOTH_BROWSER_SESSION, then \"default\".")
    var session: String?

    @Flag(name: .long, help: "Print exactly one JSON object on stdout.")
    var json = false

    func sessionID(environment: [String: String]) throws(ABError) -> SessionID {
        try SessionID(session ?? environment["FROLOTH_BROWSER_SESSION"] ?? SessionID.default.rawValue)
    }
}

struct Root: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "froloth-browser",
        abstract: "A terminal browser for AI agents and people.",
        version: BuildIdentity.version,
        subcommands: [
            OpenCommand.self,
            SnapshotCommand.self,
            ClickCommand.self,
            FillCommand.self,
            TypeCommand.self,
            PressCommand.self,
            HoverCommand.self,
            SelectCommand.self,
            DragCommand.self,
            ScrollCommand.self,
            WaitCommand.self,
            EvalCommand.self,
            ScreenshotCommand.self,
            GetCommand.self,
            BackCommand.self,
            ForwardCommand.self,
            ReloadCommand.self,
            TabCommand.self,
            DialogCommand.self,
            CookieCommand.self,
            StorageCommand.self,
            DownloadCommand.self,
            UploadCommand.self,
            PDFCommand.self,
            NetworkCommand.self,
            ConsoleCommand.self,
            RouteCommand.self,
            EmulateCommand.self,
            EventsCommand.self,
            RequestHumanCommand.self,
            TakeoverCommand.self,
            HandbackCommand.self,
            TUICommand.self,
            SessionCommand.self,
            ConnectCommand.self,
            TraceCommand.self,
            RecordCommand.self,
            ReplayCommand.self,
            SchemaCommand.self,
            MCPCommand.self,
            DaemonCommand.self,
            InstallCommand.self
        ]
    )
}

struct SessionCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "session",
        abstract: "Manage browser sessions.",
        subcommands: [Open.self, List.self, Close.self, Resume.self, Relaunch.self]
    )

    struct Open: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .sessionOpen).summary)
        static let commandName = "session open"
        @OptionGroup var options: GlobalOptions

        @Option(
            name: .long,
            help: "Named profile that outlives the session. Without it the profile is deleted on close.")
        var profile: String?

        @Option(
            name: .customLong("allow-domain"),
            help: "Host the session may open (example.com or *.example.com). Repeatable; others are blocked.")
        var allowDomains: [String] = []

        @Option(
            name: .customLong("deny-domain"),
            help: "Host the session may never open. Repeatable; deny rules win over allow rules.")
        var denyDomains: [String] = []

        @Flag(name: .long, help: "Block eval and wait --fn page scripts.")
        var noEval = false

        @Flag(name: .long, help: "Show the browser window. Without it the browser runs headless.")
        var headed = false

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let id = try options.sessionID(environment: context.environment)
            let profileName = try profile.map { name throws(ABError) in try ProfileName(name) }
            let flags = PolicyConfig(allowDomains: allowDomains, denyDomains: denyDomains, allowEval: !noEval)
            let policy = try PolicyConfig.fromEnvironment(context.environment).merging(flags)
            _ = try PolicyEngine(policy)
            let params = SessionOpenParams(
                session: id, profile: profileName, policy: policy, headless: headed ? false : nil)
            let result = try await context.daemon(autoStart: true) { connection throws(ABError) in
                try await connection.call(.sessionOpen, params: params, as: SessionOpenResult.self)
            }
            return try CommandOutput(
                result,
                text: "\(result.created ? "started" : "reused") \(describe(result.session))"
                    + detectableNote(result.session))
        }
    }

    struct List: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .sessionList).summary)
        static let commandName = "session list"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let result =
                try await context.daemonIfRunning { connection throws(ABError) in
                    try await connection.call(.sessionList, as: SessionListResult.self)
                } ?? SessionListResult(sessions: [])
            let text = result.sessions.isEmpty ? "no sessions" : result.sessions.map(describe).joined(separator: "\n")
            return try CommandOutput(result, text: text)
        }
    }

    struct Close: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .sessionClose).summary)
        static let commandName = "session close"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let id = try options.sessionID(environment: context.environment)
            let closed = try await context.daemonIfRunning { connection throws(ABError) in
                try await connection.call(.sessionClose, params: SessionParams(session: id), as: Acknowledgement.self)
            }
            guard closed != nil else {
                throw ABError(
                    .sessionNotFound, "no session named \(id)", hint: "run `froloth-browser session list`",
                    details: ["session": .string(id.rawValue)])
            }
            return try CommandOutput(SessionParams(session: id), text: "closed \(id)")
        }
    }
}

struct DaemonCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "daemon",
        abstract: "Inspect or stop the background daemon.",
        subcommands: [Status.self, Stop.self]
    )

    struct StatusOutput: Codable {
        var running: Bool
        var daemon: DaemonStatusResult?
    }

    struct StopOutput: Codable {
        var stopped: Bool
    }

    struct Status: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .daemonStatus).summary)
        static let commandName = "daemon status"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let status = try await context.daemonIfRunning { connection throws(ABError) in
                try await connection.call(.daemonStatus, as: DaemonStatusResult.self)
            }
            let text =
                status.map { "running pid \($0.pid), \($0.sessions.count) session(s), build \($0.daemonBuild)" }
                ?? "not running"
            return try CommandOutput(StatusOutput(running: status != nil, daemon: status), text: text)
        }
    }

    struct Stop: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .daemonStop).summary)
        static let commandName = "daemon stop"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let stopped = try await context.daemonIfRunning { connection throws(ABError) in
                try await connection.call(.daemonStop, as: Acknowledgement.self)
            }
            if stopped != nil {
                // Return only once the daemon and its browsers are gone, so the next command starts cleanly.
                try await context.client.waitUntilStopped()
            }
            return try CommandOutput(
                StopOutput(stopped: stopped != nil), text: stopped != nil ? "stopped" : "not running")
        }
    }
}

func describe(_ session: SessionInfo) -> String {
    let mode = session.browser.headless ? "headless" : "headed"
    let profile = session.profile.map { " profile \($0)" } ?? ""
    let browser = session.browser
    var policy = ""
    if let config = session.policy {
        policy += config.allowDomains.isEmpty ? "" : " allow=" + config.allowDomains.joined(separator: ",")
        policy += config.denyDomains.isEmpty ? "" : " deny=" + config.denyDomains.joined(separator: ",")
        policy += config.allowEval ? "" : " no-eval"
    }
    return "\(session.id) \(session.state.rawValue) \(browser.product) pid \(browser.pid) \(mode)\(profile)\(policy)"
}

/// Says what lets sites recognize the session's browser as automated, when froloth-browser started it.
func detectableNote(_ session: SessionInfo) -> String {
    guard let signals = session.browser.detectable, !signals.isEmpty else { return "" }
    return "\nsites can tell this browser is automated: " + signals.joined(separator: ", ")
}
