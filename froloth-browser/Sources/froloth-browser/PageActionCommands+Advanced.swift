import ABClient
import ABCore
import ABProtocol
import ArgumentParser

private let targetHelp: ArgumentHelp = "Target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"]."

struct HoverCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "hover",
        abstract: CommandCatalog.descriptor(for: .pageHover).summary
    )
    static let commandName = "hover"
    @OptionGroup var options: GlobalOptions

    @Argument(help: targetHelp)
    var target: String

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
        let params = PageHoverParams(
            session: session, tab: try CLIValidation.tabID(tab), target: try ActionTarget(parsing: target),
            expectedGeneration: try CLIValidation.generation(gen), includeSnapshot: snapshot ? true : nil,
            timeoutMs: try CLIValidation.timeoutMs(timeoutMs))
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageHover, params: params, as: ActionResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.actionText("hovered", result: result))
    }
}

struct SelectCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "select",
        abstract: CommandCatalog.descriptor(for: .pageSelect).summary
    )
    static let commandName = "select"
    @OptionGroup var options: GlobalOptions

    @Argument(help: targetHelp)
    var target: String

    @Argument(help: "Option values or labels to select. More than one needs a multiple select.")
    var values: [String]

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
        let params = try PageSelectParams(
            session: session, tab: try CLIValidation.tabID(tab), target: try ActionTarget(parsing: target),
            values: values, expectedGeneration: try CLIValidation.generation(gen),
            includeSnapshot: snapshot ? true : nil, timeoutMs: try CLIValidation.timeoutMs(timeoutMs)
        ).validated()
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageSelect, params: params, as: ActionResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.actionText("selected", result: result))
    }
}

struct DragCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "drag",
        abstract: CommandCatalog.descriptor(for: .pageDrag).summary
    )
    static let commandName = "drag"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Element to drag: @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"].")
    var source: String

    @Argument(help: "Element to drop on: @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"].")
    var destination: String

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
        let params = PageDragParams(
            session: session, tab: try CLIValidation.tabID(tab), source: try ActionTarget(parsing: source),
            destination: try ActionTarget(parsing: destination),
            expectedGeneration: try CLIValidation.generation(gen), includeSnapshot: snapshot ? true : nil,
            timeoutMs: try CLIValidation.timeoutMs(timeoutMs))
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageDrag, params: params, as: ActionResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.actionText("dragged", result: result))
    }
}

struct ScrollCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "scroll",
        abstract: CommandCatalog.descriptor(for: .pageScroll).summary,
        discussion: """
            Without a target or a point the wheel turns at the center of the viewport. Without --dx and \
            --dy the page scrolls 400 pixels down; a negative --dy scrolls up.
            """
    )
    static let commandName = "scroll"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Optional element to scroll over: @eN ref, css=<selector>, text=<text>, or role=<role>.")
    var target: String?

    @Option(name: .customLong("dx"), parsing: .unconditional, help: "Horizontal wheel delta in CSS pixels.")
    var deltaX: Double?

    @Option(name: .customLong("dy"), parsing: .unconditional, help: "Vertical wheel delta in CSS pixels.")
    var deltaY: Double?

    @Option(name: .customLong("x"), parsing: .unconditional, help: "Viewport X coordinate in CSS pixels. Needs --y.")
    var pointX: Double?

    @Option(name: .customLong("y"), parsing: .unconditional, help: "Viewport Y coordinate in CSS pixels. Needs --x.")
    var pointY: Double?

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
        var params = PageScrollParams(
            session: session, tab: try CLIValidation.tabID(tab),
            target: try target.map { raw throws(ABError) in try ActionTarget(parsing: raw) })
        params.x = pointX
        params.y = pointY
        params.deltaX = deltaX
        params.deltaY = deltaY
        params.expectedGeneration = try CLIValidation.generation(gen)
        params.includeSnapshot = snapshot ? true : nil
        params.timeoutMs = try CLIValidation.timeoutMs(timeoutMs)
        _ = try params.scrollRequest()
        let sent = params
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageScroll, params: sent, as: ActionResult.self)
        }
        return try CommandOutput(result, text: CLIValidation.actionText("scrolled", result: result))
    }
}
