import ABCore
import ABProtocol
import ArgumentParser

/// `trace`, `record`, and `replay`: implemented in M4.1.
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

        @Option(name: .long, help: "Chromium trace categories to include.")
        var categories: [String] = []

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            _ = (context, categories)
            await Task.yield()
            throw ABError(.internalError, "trace start is not implemented")
        }
    }

    struct Stop: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .traceStop).summary)
        static let commandName = "trace stop"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Output trace JSON file path.")
        var path: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            _ = (context, path)
            await Task.yield()
            throw ABError(.internalError, "trace stop is not implemented")
        }
    }
}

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
            _ = context
            await Task.yield()
            throw ABError(.internalError, "record start is not implemented")
        }
    }

    struct Stop: ABCommand {
        static let configuration = CommandConfiguration(abstract: CommandCatalog.descriptor(for: .recordStop).summary)
        static let commandName = "record stop"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Output recording JSON file path.")
        var path: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            _ = (context, path)
            await Task.yield()
            throw ABError(.internalError, "record stop is not implemented")
        }
    }

    struct Status: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .recordStatus).summary)
        static let commandName = "record status"
        @OptionGroup var options: GlobalOptions

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            _ = context
            await Task.yield()
            throw ABError(.internalError, "record status is not implemented")
        }
    }
}

struct ReplayCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "replay",
        abstract: "Replay a recorded action sequence against a session."
    )
    static let commandName = "replay"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Path to a recording JSON file produced by `record stop`.")
    var path: String

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        _ = (context, path)
        await Task.yield()
        throw ABError(.internalError, "replay is not implemented")
    }
}
