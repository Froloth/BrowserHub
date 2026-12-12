import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

/// `events`: the session's recent events as NDJSON, or with `--watch` a live NDJSON stream.
struct EventsCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "events",
        abstract: "Print the session's events as NDJSON, one SessionEvent per line; --watch streams new ones.",
        discussion: """
            Each line is a SessionEvent with a seq that grows by one per event. Pass the last seq you saw as \
            --since to continue where you stopped. Kinds: \
            \(SessionEventKind.allCases.map(\.rawValue).joined(separator: ", ")).
            """
    )
    static let commandName = "events"
    @OptionGroup var options: GlobalOptions

    @Flag(name: .long, help: "Keep the connection open and print new events as they happen.")
    var watch = false

    @Option(name: .long, help: "Only events with a larger seq. With --watch, replay retained events first.")
    var since: Int?

    @Option(name: .long, help: "Print at most this many events, from 1 to 500 (not with --watch).")
    var limit: Int?

    @Option(name: .long, help: "Comma-separated event kinds to keep, such as navigated,consoleAdded.")
    var kinds: String?

    @Option(name: .long, help: "With --watch: stop after this many events.")
    var maxEvents: Int?

    @Option(name: .long, help: "With --watch: stop after this many milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let kindSet = try SessionEventKind.parseList(kinds ?? "")
        guard (since ?? 0) >= 0 else {
            throw ABError(.invalidArguments, "since must be 0 or more")
        }
        let filter = SessionEventFilter(since: UInt64(since ?? 0), kinds: kindSet)
        if watch {
            return try await streamEvents(session, filter: filter, context: context)
        }
        guard maxEvents == nil, timeoutMs == nil else {
            throw ABError(.invalidArguments, "--max-events and --timeout-ms need --watch")
        }
        let params = EventsListParams(session: session, filter: filter, limit: try CLIValidation.listLimit(limit))
        let result = try await CLIValidation.withExistingSession(
            session, in: context
        ) { connection throws(ABError) in
            try await connection.call(.eventsList, params: params, as: EventsListResult.self)
        }
        if options.json {
            return try CommandOutput(result, text: "")
        }
        for event in result.events {
            Self.writeLine(event)
        }
        return try CommandOutput.streamed(result)
    }

    private func streamEvents(
        _ session: SessionID,
        filter: SessionEventFilter,
        context: CommandContext
    ) async throws(ABError) -> CommandOutput {
        guard limit == nil else {
            throw ABError(.invalidArguments, "--limit does not apply to --watch; use --max-events")
        }
        if let maxEvents, maxEvents < 1 {
            throw ABError(.invalidArguments, "max-events must be at least 1")
        }
        if let timeoutMs, !(1...86_400_000).contains(timeoutMs) {
            throw ABError(.invalidArguments, "timeout-ms must be between 1 and 86400000")
        }
        let params = EventsSubscribeParams(
            session: session, filter: since == nil ? nil : filter, maxEvents: maxEvents, timeoutMs: timeoutMs)
        var subscribe = params
        subscribe.kinds = filter.kinds.isEmpty ? nil : filter.kinds.map(\.rawValue).sorted()
        let request = subscribe
        let end = try await CLIValidation.withExistingSession(
            session, in: context
        ) { connection throws(ABError) in
            try await connection.streamEvents(request) { event in
                Self.writeLine(event)
            }
        }
        return try CommandOutput.streamed(end)
    }

    /// Writes one event as a JSON line straight to stdout, so a reader sees it at once.
    private static func writeLine(_ event: SessionEvent) {
        guard let bytes = try? JSONCoding.encode(event) else { return }
        FileHandle.standardOutput.write(Data(bytes + [UInt8(ascii: "\n")]))
    }
}
