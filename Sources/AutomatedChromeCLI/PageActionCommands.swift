import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

struct ClickCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "click",
        abstract: CommandCatalog.descriptor(for: .pageClick).summary
    )
    static let commandName = "click"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"].")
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

    @Argument(help: "Target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"].")
    var target: String

    @Argument(help: "Value or option to fill. Use --secret-stdin or --secret-env for secrets.")
    var value: String?

    @Flag(name: .long, help: "Read the value from standard input, without one trailing line break.")
    var secretStdin = false

    @Option(name: .long, help: "Read the value from the named environment variable.")
    var secretEnv: String?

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
        let source = try SecretSource.select(
            argument: value, fromStandardInput: secretStdin, environmentName: secretEnv)
        let fillValue = try Self.read(source, environment: context.environment)
        let isSecret = secretStdin || secretEnv != nil
        let fillParams = PageFillParams(
            session: session, tab: parsedTab, target: parsedTarget, value: fillValue,
            secretEnv: secretEnv, secret: isSecret ? true : nil, expectedGeneration: validatedGen,
            includeSnapshot: snapshot ? true : nil, timeoutMs: validatedTimeout)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageFill, params: fillParams, as: ActionResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.actionText("filled", result: result))
    }

    private static func read(
        _ source: SecretSource,
        environment: [String: String]
    ) throws(ABError) -> Redacted<String> {
        switch source {
        case .argument(let value):
            return value
        case .environment(let name):
            return try SecretSource.environmentValue(name, in: environment)
        case .standardInput:
            let data = FileHandle.standardInput.readDataToEndOfFile()
            return try SecretSource.standardInputValue(Array(data))
        }
    }
}

struct TypeCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: CommandCatalog.descriptor(for: .pageType).summary
    )
    static let commandName = "type"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"].")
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

    @Option(
        name: .long,
        help: "Optional target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"] to focus first.")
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
