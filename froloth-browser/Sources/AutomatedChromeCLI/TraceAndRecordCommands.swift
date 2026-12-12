import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

/// `trace start|stop`: a browser-wide Chromium performance trace.
struct TraceCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "trace",
        abstract: "Capture a Chromium performance trace for a session.",
        subcommands: [Start.self, Stop.self]
    )

    struct Start: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .traceStart).summary)
        static let commandName = "trace start"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Chromium trace categories to include. Repeatable; defaults to timeline categories.")
        var categories: [String] = []

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = TraceStartParams(session: session, categories: categories.isEmpty ? nil : categories)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.traceStart, params: params, as: TraceStartResult.self)
            }
            return try CommandOutput(
                result, text: "tracing \(session) (\(result.categories.joined(separator: ",")))")
        }
    }

    struct Stop: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .traceStop).summary)
        static let commandName = "trace stop"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Output trace JSON file path.")
        var path: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = TraceStopParams(
                session: session,
                path: try path.map { path throws(ABError) in try CLIPaths.absolute(path, purpose: "trace output") })
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.traceStop, params: params, as: TraceStopResult.self)
            }
            return try CommandOutput(
                result, text: "wrote \(result.events) trace event(s), \(result.bytes) bytes, to \(result.path)")
        }
    }
}

/// `record start|stop|status`: a redacted, replayable list of the session's actions.
struct RecordCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "record",
        abstract: "Record session actions as a redacted, replayable sequence.",
        subcommands: [Start.self, Stop.self, Status.self]
    )

    struct Start: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .recordStart).summary)
        static let commandName = "record start"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .recordStart, params: SessionParams(session: session), as: RecordStartResult.self)
            }
            return try CommandOutput(
                result, text: result.started ? "recording \(session)" : "already recording \(session)")
        }
    }

    struct Stop: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .recordStop).summary)
        static let commandName = "record stop"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Output recording JSON file path.")
        var path: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = RecordStopParams(
                session: session,
                path: try path.map { path throws(ABError) in try CLIPaths.absolute(path, purpose: "recording output") })
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.recordStop, params: params, as: RecordStopResult.self)
            }
            return try CommandOutput(
                result, text: "wrote \(result.steps) step(s), \(result.redactedSteps) redacted, to \(result.path)")
        }
    }

    struct Status: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .recordStatus).summary)
        static let commandName = "record status"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(
                    .recordStatus, params: SessionParams(session: session), as: RecordStatusResult.self)
            }
            let state = result.recording ? "recording, \(result.steps) step(s)" : "not recording"
            return try CommandOutput(result, text: "\(session) \(state)")
        }
    }
}

/// `replay <path>`: runs a recording's steps, in order, against a session.
struct ReplayCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "replay",
        abstract: "Replay a recorded action sequence against a session."
    )
    static let commandName = "replay"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Path to a recording JSON file produced by `record stop`.")
    var path: String

    struct Output: Codable {
        var session: SessionID
        var path: String
        var steps: Int
        /// `@eN` targets that a selector recorded with the step replaced.
        var resolvedRefs: Int
    }

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let file = try CLIPaths.absolute(path, purpose: "recording")
        guard let data = FileManager.default.contents(atPath: file) else {
            throw ABError(.invalidArguments, "cannot read the recording at \(file)")
        }
        let recording = try ActionRecording.decode(Array(data))
        // Every step is checked, and every secret resolved, before the first one runs.
        let calls = try ReplayPlanner.calls(for: recording, session: session, environment: context.environment)
        let resolvedRefs = try await context.daemon(autoStart: true) { connection throws(ABError) in
            var replaced = 0
            for call in calls {
                let resolved = try await ReplayResolver.resolve(call, session: session, on: connection)
                if resolved.needsSnapshot {
                    _ = try await connection.call(
                        .pageSnapshot, params: PageSnapshotParams(session: session, tab: call.tab), as: JSONValue.self)
                }
                _ = try await connection.call(call.method, params: resolved.params, as: JSONValue.self)
                replaced += resolved.replacedRefs
            }
            return replaced
        }
        return try CommandOutput(
            Output(session: session, path: file, steps: calls.count, resolvedRefs: resolvedRefs),
            text: "replayed \(calls.count) step(s) in \(session)")
    }
}

/// One daemon call of a replay.
struct ReplayCall: Sendable {
    var method: RPCMethod
    var params: any Encodable & Sendable
    var tab: TabID?
    /// The `@eN` targets of the step, each with the selectors recorded for its element.
    var refSlots: [ReplayRefSlot] = []

    /// True when the step targets an `@eN` ref, which only exists after a snapshot.
    var needsRefs: Bool { !refSlots.isEmpty }
}

/// Turns recorded steps into daemon calls. Pure apart from reading `environment`.
enum ReplayPlanner {
    static func calls(
        for recording: ActionRecording,
        session: SessionID,
        environment: [String: String]
    ) throws(ABError) -> [ReplayCall] {
        var calls: [ReplayCall] = []
        for (index, step) in recording.steps.enumerated() {
            guard let method = RPCMethod(rawValue: step.method) else {
                throw ABError(
                    .invalidArguments, "step \(index + 1) uses the unknown method \(String(step.method.prefix(64)))")
            }
            guard method != .controlHumanInput else {
                throw refusal(index, step, "a person acted here and their input was never recorded")
            }
            let params = try params(for: method, step: step, index: index, session: session, environment: environment)
            calls.append(
                ReplayCall(method: method, params: params, tab: step.tab, refSlots: refSlots(of: step, method)))
        }
        return calls
    }

    /// The targets of a step that are refs. The source of a drag is recorded as the step's target.
    private static func refSlots(of step: RecordedStep, _ method: RPCMethod) -> [ReplayRefSlot] {
        var slots: [ReplayRefSlot] = []
        if case .elementRef = step.target {
            slots.append(
                ReplayRefSlot(key: method == .pageDrag ? "source" : "target", fallbacks: step.fallbackTargets ?? []))
        }
        if case .elementRef = step.destination {
            slots.append(ReplayRefSlot(key: "destination", fallbacks: step.destinationFallbacks ?? []))
        }
        return slots
    }

    private static func params(
        for method: RPCMethod,
        step: RecordedStep,
        index: Int,
        session: SessionID,
        environment: [String: String]
    ) throws(ABError) -> any Encodable & Sendable {
        switch method {
        case .pageFill:
            let target = try required(step.target, "target", index)
            let value = try fillValue(step, index: index, environment: environment)
            return PageFillParams(
                session: session, tab: step.tab, target: target, value: value, secretEnv: step.secretEnv,
                secret: step.secretEnv != nil ? true : nil)
        case .pageType:
            guard !step.isRedacted else {
                throw refusal(
                    index, step, "the typed text was withheld because it was secret or went into a password field")
            }
            return PageTypeParams(
                session: session, tab: step.tab, target: try required(step.target, "target", index),
                text: try required(step.text, "text", index))
        default:
            return try navigationParams(for: method, step: step, index: index, session: session)
        }
    }

    private static func navigationParams(
        for method: RPCMethod,
        step: RecordedStep,
        index: Int,
        session: SessionID
    ) throws(ABError) -> any Encodable & Sendable {
        switch method {
        case .pageOpen:
            return PageOpenParams(session: session, tab: step.tab, url: try required(step.url, "url", index))
        case .pageClick:
            return PageClickParams(
                session: session, tab: step.tab, target: try required(step.target, "target", index),
                button: step.button, doubleClick: step.doubleClick)
        case .pagePress:
            return PagePressParams(
                session: session, tab: step.tab, key: try required(step.key, "key", index), target: step.target)
        case .pageHover, .pageSelect, .pageDrag, .pageScroll:
            return try pointerParams(for: method, step: step, index: index, session: session)
        case .pageBack, .pageForward, .pageReload:
            return PageHistoryParams(session: session, tab: step.tab)
        case .tabNew:
            return TabNewParams(session: session, url: step.url)
        case .tabSwitch:
            return TabSwitchParams(session: session, tab: try required(step.tab, "tab", index))
        case .tabClose:
            return TabCloseParams(session: session, tab: step.tab)
        default:
            throw ABError(
                .invalidArguments, "step \(index + 1) uses \(method.rawValue), which a recording cannot replay")
        }
    }

    private static func pointerParams(
        for method: RPCMethod,
        step: RecordedStep,
        index: Int,
        session: SessionID
    ) throws(ABError) -> any Encodable & Sendable {
        switch method {
        case .pageHover:
            return PageHoverParams(session: session, tab: step.tab, target: try required(step.target, "target", index))
        case .pageSelect:
            return try PageSelectParams(
                session: session, tab: step.tab, target: try required(step.target, "target", index),
                values: try required(step.values, "values", index)
            ).validated()
        case .pageDrag:
            return PageDragParams(
                session: session, tab: step.tab, source: try required(step.target, "target", index),
                destination: try required(step.destination, "destination", index))
        default:
            var scroll = PageScrollParams(session: session, tab: step.tab, target: step.target)
            scroll.x = step.x
            scroll.y = step.y
            scroll.deltaX = step.deltaX
            scroll.deltaY = step.deltaY
            _ = try scroll.scrollRequest()
            return scroll
        }
    }

    /// The recorded value, or the value of the step's environment variable. A redacted step without one
    /// cannot be replayed.
    private static func fillValue(
        _ step: RecordedStep,
        index: Int,
        environment: [String: String]
    ) throws(ABError) -> Redacted<String> {
        if let name = step.secretEnv {
            guard let value = environment[name] else {
                throw ABError(
                    .invalidArguments, "step \(index + 1) needs the environment variable \(name), which is not set",
                    hint: "export \(name) with the secret and run replay again",
                    details: ["step": .number(Double(index + 1)), "variable": .string(name)])
            }
            return Redacted(value)
        }
        guard !step.isRedacted else {
            throw refusal(index, step, "the value was withheld because it was secret or went into a password field")
        }
        return Redacted(try required(step.value, "value", index))
    }

    private static func required<T>(_ value: T?, _ field: String, _ index: Int) throws(ABError) -> T {
        guard let value else {
            throw ABError(.invalidArguments, "step \(index + 1) of the recording has no \(field)")
        }
        return value
    }

    private static func refusal(_ index: Int, _ step: RecordedStep, _ reason: String) -> ABError {
        ABError(
            .invalidArguments, "step \(index + 1) (\(step.method)) cannot be replayed: \(reason)",
            hint: "record that step again with `fill --secret-env <NAME>`, or run it by hand",
            details: ["step": .number(Double(index + 1)), "method": .string(step.method)])
    }
}
