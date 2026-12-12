import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

struct SnapshotCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "snapshot",
        abstract: CommandCatalog.descriptor(for: .pageSnapshot).summary
    )
    static let commandName = "snapshot"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Snapshot mode: interactive, full, or text.")
    var mode: String?

    @Option(name: .long, help: "Element or frame ref (@eN or @fN) whose subtree is the whole snapshot.")
    var scope: String?

    @Option(name: .long, help: "Levels of the tree to keep, from 1; deeper nodes are counted, not shown.")
    var depth: Int?

    @Flag(name: .long, help: "Keep only content inside the viewport.")
    var viewport = false

    @Flag(name: .long, help: "Show only what changed since the previous snapshot of the same mode.")
    var diff = false

    @Option(name: .long, help: "Size budget for the text form, at 4 bytes per token.")
    var maxTokens: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let params = try PageSnapshotParams(
            session: session,
            tab: CLIValidation.tabID(tab),
            mode: CLIValidation.snapshotMode(mode),
            scope: scope.map { raw throws(ABError) in try Ref(parsing: raw) },
            depth: depth,
            viewport: viewport ? true : nil,
            diff: diff ? true : nil,
            maxTokens: maxTokens
        ).validated()
        let snapshot = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageSnapshot, params: params, as: Snapshot.self)
        }
        return try CommandOutput(snapshot, text: SnapshotRenderer.text(snapshot))
    }
}

struct WaitCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "wait",
        abstract: CommandCatalog.descriptor(for: .pageWait).summary
    )
    static let commandName = "wait"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Optional target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"].")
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

    @Flag(
        name: .long,
        help: "Run in the page's main world, which pages can detect; the default world sees only the DOM.")
    var mainWorld = false

    @Flag(name: .long, help: "Wait for the next download to finish instead of a page condition.")
    var download = false

    @Option(name: .long, help: "With --download: move the finished file to this path.")
    var saveAs: String?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    @Option(
        name: .customLong("for"),
        help: "Wait for a session condition instead: human-done (the agent controls the session again).")
    var condition: String?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        if let condition {
            guard condition == Self.humanDone else {
                throw ABError(.invalidArguments, "unknown --for condition", hint: "use --for human-done")
            }
            return try await waitForHumanDone(session: session, context: context)
        }
        let parsedTab = try CLIValidation.tabID(tab)
        if download || saveAs != nil {
            return try await waitForDownload(session: session, tab: parsedTab, context: context)
        }
        let parsedTarget = try target.map { raw throws(ABError) in try ActionTarget(parsing: raw) }
        let parsedState = try CLIValidation.waitState(state)
        let validatedTimeout = try CLIValidation.timeoutMs(timeoutMs)
        let params = PageWaitParams(
            session: session, tab: parsedTab, target: parsedTarget, state: parsedState,
            text: text, url: url, load: load ? true : nil, fn: fn, world: mainWorld ? .main : nil,
            timeoutMs: validatedTimeout)
        _ = try params.waitSpec()
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageWait, params: params, as: PageWaitResult.self)
        }
        return try CommandOutput(result, text: "matched gen=\(result.generation) \(result.url)")
    }

    private func waitForDownload(
        session: SessionID,
        tab: TabID?,
        context: CommandContext
    ) async throws(ABError) -> CommandOutput {
        guard download else {
            throw ABError(.invalidArguments, "--save-as needs --download")
        }
        guard target == nil, state == nil, text == nil, url == nil, !load, fn == nil else {
            throw ABError(.invalidArguments, "--download cannot be combined with page conditions")
        }
        let params = DownloadWaitParams(
            session: session, tab: tab, timeoutMs: try CLIValidation.timeoutMs(timeoutMs),
            saveAs: try saveAs.map { path throws(ABError) in try CLIPaths.absolute(path, purpose: "--save-as") })
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.downloadWait, params: params, as: DownloadWaitResult.self)
        }
        return try CommandOutput(result, text: DownloadCommand.describe(result.download))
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

    @Flag(
        name: .long,
        help: "Run in the page's main world, which pages can detect; the default world sees only the DOM.")
    var mainWorld = false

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
                params: PageEvalParams(
                    session: session, tab: parsedTab, expression: expression, world: mainWorld ? .main : nil,
                    timeoutMs: validatedTimeout),
                as: PageEvalResult.self
            )
        }
        return try CommandOutput(
            result, text: Self.formatValue(result.value) + CLIValidation.dialogText(result.dialog))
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
            return String(bytes: bytes, encoding: .utf8) ?? ""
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

    @Argument(help: "Optional target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"].")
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
            text = String(bytes: bytes, encoding: .utf8) ?? ""
        }
        return try CommandOutput(result, text: text)
    }
}
