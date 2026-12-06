import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

enum CLIValidation {
    static func tabID(_ raw: String?) throws(ABError) -> TabID? {
        guard let raw else { return nil }
        return try TabID(parsing: raw)
    }
    static func timeoutMs(_ value: Int?) throws(ABError) -> Int? {
        guard let value else { return nil }
        guard (1...600_000).contains(value) else {
            throw ABError(.invalidArguments, "timeout-ms must be between 1 and 600000")
        }
        return value
    }

    static func generation(_ value: Int?) throws(ABError) -> Int? {
        guard let value else { return nil }
        guard value >= 1 else {
            throw ABError(.invalidArguments, "gen must be at least 1")
        }
        return value
    }

    static func snapshotMode(_ raw: String?) throws(ABError) -> SnapshotMode? {
        guard let raw else { return nil }
        guard let mode = SnapshotMode(rawValue: raw) else {
            throw ABError(.invalidArguments, "invalid snapshot mode \(raw)", hint: "use interactive or full")
        }
        return mode
    }

    static func mouseButton(_ raw: String?) throws(ABError) -> MouseButton? {
        guard let raw else { return nil }
        guard let button = MouseButton(rawValue: raw) else {
            throw ABError(.invalidArguments, "invalid mouse button \(raw)", hint: "use left, middle, or right")
        }
        return button
    }

    static func waitState(_ raw: String?) throws(ABError) -> TargetWaitState? {
        guard let raw else { return nil }
        guard let state = TargetWaitState(rawValue: raw) else {
            throw ABError(
                .invalidArguments, "invalid wait state \(raw)",
                hint: "use visible, attached, hidden, or detached")
        }
        return state
    }

    static func property(_ raw: String) throws(ABError) -> PageProperty {
        guard let prop = PageProperty(rawValue: raw) else {
            throw ABError(
                .invalidArguments, "unknown property \(raw)",
                hint: "use url, title, text, value, html, attr, or count")
        }
        return prop
    }

    static func withExistingSession<Result: Sendable>(
        _ session: SessionID,
        in context: CommandContext,
        _ body: (DaemonConnection) async throws(ABError) -> Result
    ) async throws(ABError) -> Result {
        guard let result = try await context.daemonIfRunning(body) else {
            throw ABError(
                .sessionNotFound,
                "no session named \(session)",
                hint: "run `agent-browser open <url>` or `agent-browser session open`",
                details: ["session": .string(session.rawValue)]
            )
        }
        return result
    }

    static func actionText(_ verb: String, result: ActionResult) -> String {
        var line = "\(verb) gen=\(result.generation)"
        if result.navigated { line += " navigated" }
        if result.domChanged { line += " changed" }
        if let openedTab = result.openedTab { line += " opened=\(openedTab)" }
        line += " \(result.url)"
        if let snapshot = result.snapshot {
            return line + "\n" + SnapshotRenderer.text(snapshot)
        }
        return line
    }

    static func navigationText(_ result: PageNavigationResult) -> String {
        let state = result.navigated ? "navigated" : "unchanged"
        return "\(state) gen=\(result.generation) \(result.url) \"\(result.title)\""
    }
}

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
        let result = try await context.daemon(autoStart: true) { connection throws(ABError) in
            try await connection.call(
                .pageOpen,
                params: PageOpenParams(session: session, tab: parsedTab, url: parsedURL, timeoutMs: validatedTimeout),
                as: PageNavigationResult.self
            )
        }
        return try CommandOutput(result, text: CLIValidation.navigationText(result))
    }
}

struct SnapshotCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "snapshot",
        abstract: CommandCatalog.descriptor(for: .pageSnapshot).summary
    )
    static let commandName = "snapshot"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Snapshot mode: interactive or full.")
    var mode: String?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let parsedMode = try CLIValidation.snapshotMode(mode)
        let snapshot = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageSnapshot,
                params: PageSnapshotParams(session: session, tab: parsedTab, mode: parsedMode),
                as: Snapshot.self
            )
        }
        return try CommandOutput(snapshot, text: SnapshotRenderer.text(snapshot))
    }
}

struct ClickCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "click",
        abstract: CommandCatalog.descriptor(for: .pageClick).summary
    )
    static let commandName = "click"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Target @eN ref or css=<selector>.")
    var target: String

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Mouse button: left, middle, or right.")
    var button: String?

    @Flag(name: .long, help: "Perform a double click.")
    var double = false

    @Option(name: .long, help: "Expected snapshot generation.")
    var gen: Int?

    @Flag(name: .long, help: "Include the post-action snapshot.")
    var snapshot = false

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let parsedTarget = try ActionTarget(parsing: target)
        let parsedButton = try CLIValidation.mouseButton(button)
        let validatedGen = try CLIValidation.generation(gen)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageClick,
                params: PageClickParams(
                    session: session, tab: parsedTab, target: parsedTarget, button: parsedButton,
                    doubleClick: double ? true : nil, expectedGeneration: validatedGen,
                    includeSnapshot: snapshot ? true : nil, timeoutMs: validatedTimeout),
                as: ActionResult.self
            )
        }
        return try CommandOutput(result, text: CLIValidation.actionText("clicked", result: result))
    }
}

struct FillCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "fill",
        abstract: CommandCatalog.descriptor(for: .pageFill).summary
    )
    static let commandName = "fill"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Target @eN ref or css=<selector>.")
    var target: String

    @Argument(help: "Value or option to fill.")
    var value: String

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Expected snapshot generation.")
    var gen: Int?

    @Flag(name: .long, help: "Include the post-action snapshot.")
    var snapshot = false

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let parsedTarget = try ActionTarget(parsing: target)
        let validatedGen = try CLIValidation.generation(gen)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageFill,
                params: PageFillParams(
                    session: session, tab: parsedTab, target: parsedTarget, value: value,
                    expectedGeneration: validatedGen, includeSnapshot: snapshot ? true : nil,
                    timeoutMs: validatedTimeout),
                as: ActionResult.self
            )
        }
        return try CommandOutput(result, text: CLIValidation.actionText("filled", result: result))
    }
}

struct TypeCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: CommandCatalog.descriptor(for: .pageType).summary
    )
    static let commandName = "type"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Target @eN ref or css=<selector>.")
    var target: String

    @Argument(help: "Text to type.")
    var text: String

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Expected snapshot generation.")
    var gen: Int?

    @Flag(name: .long, help: "Include the post-action snapshot.")
    var snapshot = false

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let parsedTarget = try ActionTarget(parsing: target)
        let validatedGen = try CLIValidation.generation(gen)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageType,
                params: PageTypeParams(
                    session: session, tab: parsedTab, target: parsedTarget, text: text,
                    expectedGeneration: validatedGen, includeSnapshot: snapshot ? true : nil,
                    timeoutMs: validatedTimeout),
                as: ActionResult.self
            )
        }
        return try CommandOutput(result, text: CLIValidation.actionText("typed", result: result))
    }
}

struct PressCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "press",
        abstract: CommandCatalog.descriptor(for: .pagePress).summary
    )
    static let commandName = "press"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Key name or combination, such as Enter or Shift+Tab.")
    var key: String

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Optional target @eN ref or css=<selector> to focus first.")
    var target: String?

    @Option(name: .long, help: "Expected snapshot generation.")
    var gen: Int?

    @Flag(name: .long, help: "Include the post-action snapshot.")
    var snapshot = false

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        _ = try KeyPress(parsing: key)
        let parsedTarget = try target.map { raw throws(ABError) in try ActionTarget(parsing: raw) }
        let validatedGen = try CLIValidation.generation(gen)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pagePress,
                params: PagePressParams(
                    session: session, tab: parsedTab, key: key, target: parsedTarget,
                    expectedGeneration: validatedGen, includeSnapshot: snapshot ? true : nil,
                    timeoutMs: validatedTimeout),
                as: ActionResult.self
            )
        }
        return try CommandOutput(result, text: CLIValidation.actionText("pressed \(key)", result: result))
    }
}

struct WaitCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait",
        abstract: CommandCatalog.descriptor(for: .pageWait).summary
    )
    static let commandName = "wait"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Optional target @eN ref or css=<selector>.")
    var target: String?

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Expected target state: visible, attached, hidden, or detached.")
    var state: String?

    @Option(name: .long, help: "Text substring to wait for.")
    var text: String?

    @Option(name: .long, help: "URL substring to wait for.")
    var url: String?

    @Flag(name: .long, help: "Wait for document load completion.")
    var load = false

    @Option(name: .long, help: "JavaScript predicate expression.")
    var fn: String?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let parsedTarget = try target.map { raw throws(ABError) in try ActionTarget(parsing: raw) }
        let parsedState = try CLIValidation.waitState(state)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let params = PageWaitParams(
            session: session, tab: parsedTab, target: parsedTarget, state: parsedState,
            text: text, url: url, load: load ? true : nil, fn: fn, timeoutMs: validatedTimeout)
        _ = try params.waitSpec()
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageWait, params: params, as: PageWaitResult.self)
        }
        return try CommandOutput(result, text: "matched gen=\(result.generation) \(result.url)")
    }
}

struct EvalCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "eval",
        abstract: CommandCatalog.descriptor(for: .pageEval).summary
    )
    static let commandName = "eval"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "JavaScript expression to evaluate.")
    var expression: String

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
                .pageEval,
                params: PageEvalParams(session: session, tab: parsedTab, expression: expression, timeoutMs: validatedTimeout),
                as: PageEvalResult.self
            )
        }
        return try CommandOutput(result, text: Self.formatValue(result.value))
    }

    private static func formatValue(_ value: JSONValue) -> String {
        switch value {
        case .null: return "null"
        case .string(let text): return text
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let num):
            if let int = Int64(exactly: num) { return String(int) }
            return String(num)
        case .array, .object:
            let bytes = (try? JSONCoding.encode(value)) ?? []
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}

struct ScreenshotCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "screenshot",
        abstract: CommandCatalog.descriptor(for: .pageScreenshot).summary
    )
    static let commandName = "screenshot"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Destination PNG file path.")
    var output: String?

    @Flag(name: .long, help: "Capture beyond the viewport.")
    var full = false

    @Flag(name: .long, help: "Return base64 image data inline instead of a file path.")
    var inline = false

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let resolvedOutput = output.map { raw in
            URL(
                fileURLWithPath: raw,
                relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            ).standardizedFileURL.path
        }
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageScreenshot,
                params: PageScreenshotParams(
                    session: session, tab: parsedTab, outputPath: resolvedOutput,
                    fullPage: full ? true : nil, inline: inline ? true : nil),
                as: PageScreenshotResult.self
            )
        }
        let text = result.path ?? "captured \(result.bytes) bytes"
        return try CommandOutput(result, text: text)
    }
}

struct GetCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "get",
        abstract: CommandCatalog.descriptor(for: .pageGet).summary
    )
    static let commandName = "get"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Property name: url, title, text, value, html, attr, or count.")
    var property: String

    @Argument(help: "Optional target @eN ref or css=<selector>.")
    var target: String?

    @Argument(help: "Optional attribute name when property is attr.")
    var attributeArg: String?

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Attribute name when property is attr.")
    var attr: String?

    @Option(name: .long, help: "Expected snapshot generation.")
    var gen: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let parsedTab = try CLIValidation.tabID(tab)
        let parsedProperty = try CLIValidation.property(property)
        let parsedTarget = try target.map { raw throws(ABError) in try ActionTarget(parsing: raw) }
        if attr != nil, attributeArg != nil {
            throw ABError(.invalidArguments, "pass the attribute name once, either as an argument or with --attr")
        }
        let effectiveAttribute = attr ?? attributeArg
        try parsedProperty.validate(target: parsedTarget, attribute: effectiveAttribute)
        let validatedGen = try CLIValidation.generation(gen)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(
                .pageGet,
                params: PageGetParams(
                    session: session, tab: parsedTab, property: parsedProperty, target: parsedTarget,
                    attribute: effectiveAttribute, expectedGeneration: validatedGen),
                as: PageGetResult.self
            )
        }
        let text: String
        switch result.value {
        case .null: text = ""
        case .string(let string): text = string
        case .bool(let flag): text = flag ? "true" : "false"
        case .number(let number):
            text = Int64(exactly: number).map(String.init) ?? String(number)
        case .array, .object:
            let bytes = (try? JSONCoding.encode(result.value)) ?? []
            text = String(decoding: bytes, as: UTF8.self)
        }
        return try CommandOutput(result, text: text)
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
