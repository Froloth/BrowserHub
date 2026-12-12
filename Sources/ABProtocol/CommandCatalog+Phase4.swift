/// The descriptors of Phase 4 screencast, HAR, trace, and action-recording commands: the family of the
/// `CommandCatalog` ring before the closing one in `CommandCatalog+AdvancedActions`.
extension CommandCatalog {
    static func phase4Descriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .pageScreencast: pageScreencastDescriptor
        case .networkHar: networkHarDescriptor
        case .traceStart: traceStartDescriptor
        case .traceStop: traceStopDescriptor
        case .recordStart: recordStartDescriptor
        case .recordStop: recordStopDescriptor
        case .recordStatus: recordStatusDescriptor
        default: advancedActionDescriptor(for: method)
        }
    }

    private static let pageScreencastDescriptor = CommandDescriptor(
        method: .pageScreencast, summary: "Control pixel screencast streaming for a tab and read the latest frame.",
        isMutating: false,
        parameters: [
            sessionParameter,
            CommandParameter("action", .string, summary: "Screencast action: start, stop, or frame."),
            tabParameter,
            CommandParameter("maxWidth", .integer, isRequired: false, summary: "Maximum frame width in pixels."),
            CommandParameter("maxHeight", .integer, isRequired: false, summary: "Maximum frame height in pixels."),
            CommandParameter("quality", .integer, isRequired: false, summary: "JPEG/PNG quality hint from 1 to 100.")
        ])

    private static let networkHarDescriptor = CommandDescriptor(
        method: .networkHar, summary: "Export recorded network activity of a tab as HAR 1.2 JSON.",
        isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "path", .string, isRequired: false,
                summary: "Output HAR 1.2 file path. Defaults to the session artifacts directory."),
            CommandParameter(
                "showSensitive", .boolean, isRequired: false,
                summary: "Include credential headers and cookies instead of [REDACTED].")
        ])

    private static let traceStartDescriptor = CommandDescriptor(
        method: .traceStart, summary: "Start recording a Chromium trace for the session.",
        isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter(
                "categories", .stringList, isRequired: false, summary: "Chromium trace categories to record.")
        ])

    private static let traceStopDescriptor = CommandDescriptor(
        method: .traceStop, summary: "Stop Chromium tracing and write the trace JSON file.",
        isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter(
                "path", .string, isRequired: false,
                summary: "Output trace JSON file path. Defaults to the session artifacts directory.")
        ])

    private static let recordStartDescriptor = CommandDescriptor(
        method: .recordStart, summary: "Start recording agent actions in the session.",
        isMutating: true,
        parameters: [sessionParameter])

    private static let recordStopDescriptor = CommandDescriptor(
        method: .recordStop, summary: "Stop action recording and write the replayable recording file.",
        isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter(
                "path", .string, isRequired: false,
                summary: "Output recording JSON file path. Defaults to the session artifacts directory.")
        ])

    private static let recordStatusDescriptor = CommandDescriptor(
        method: .recordStatus, summary: "Show whether action recording is active and how many steps are recorded.",
        isMutating: false,
        parameters: [sessionParameter])
}
