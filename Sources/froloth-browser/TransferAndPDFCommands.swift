import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

/// Paths given on the command line are relative to the caller's directory; the daemon needs absolute ones.
enum CLIPaths {
    static func absolute(_ path: String, purpose: String) throws(ABError) -> String {
        let joined = PathSandbox.absolute(path, relativeTo: FileManager.default.currentDirectoryPath)
        return try PathSandbox().validate(joined, purpose: purpose)
    }
}

struct DownloadCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "download",
        abstract: "Inspect downloads. Use `wait --download` to wait for one to finish.",
        subcommands: [List.self]
    )

    struct List: ABCommand {
        static let configuration = CommandConfiguration(
            abstract: CommandCatalog.descriptor(for: .downloadList).summary)
        static let commandName = "download list"
        @OptionGroup var options: GlobalOptions

        @Option(name: .long, help: "Only downloads started by this tab, such as t1.")
        var tab: String?

        func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
            let session = try options.sessionID(environment: context.environment)
            let params = PageTabParams(session: session, tab: try CLIValidation.tabID(tab))
            let result = try await CLIValidation.withExistingSession(
                session, in: context
            ) { connection throws(ABError) in
                try await connection.call(.downloadList, params: params, as: DownloadListResult.self)
            }
            let lines = result.downloads.map(DownloadCommand.describe)
            return try CommandOutput(result, text: lines.isEmpty ? "no downloads" : lines.joined(separator: "\n"))
        }
    }

    static func describe(_ download: DownloadRecord) -> String {
        let total = download.totalBytes.map { "/\($0)" } ?? ""
        let tab = download.tab.map { " tab=\($0)" } ?? ""
        let path = download.path.map { " \($0)" } ?? ""
        return "\(download.state.rawValue) \(download.receivedBytes)\(total) \(download.suggestedFilename)\(path)\(tab)"
    }
}

struct UploadCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "upload",
        abstract: CommandCatalog.descriptor(for: .pageUpload).summary
    )
    static let commandName = "upload"
    @OptionGroup var options: GlobalOptions

    @Argument(help: "Target @eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"] of a file input.")
    var target: String

    @Argument(help: "Files to set; relative paths start at the current directory.")
    var files: [String]

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    @Option(name: .long, help: "Expected snapshot generation.")
    var gen: Int?

    @Option(name: .long, help: "Timeout in milliseconds.")
    var timeoutMs: Int?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        var paths: [String] = []
        for file in files {
            paths.append(try CLIPaths.absolute(file, purpose: "upload"))
        }
        let params = PageUploadParams(
            session: session, tab: try CLIValidation.tabID(tab), target: try ActionTarget(parsing: target),
            files: paths, expectedGeneration: try CLIValidation.generation(gen),
            timeoutMs: try CLIValidation.timeoutMs(timeoutMs))
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pageUpload, params: params, as: PageUploadResult.self)
        }
        return try CommandOutput(result, text: "uploaded \(result.files.count) file(s) gen=\(result.generation)")
    }
}

struct PDFCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "pdf",
        abstract: CommandCatalog.descriptor(for: .pagePDF).summary
    )
    static let commandName = "pdf"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Destination file. Defaults to artifacts/<session>/page-<tab>-<n>.pdf.")
    var output: String?

    @Flag(name: .long, help: "Use landscape orientation.")
    var landscape = false

    @Flag(name: .long, help: "Print background graphics.")
    var background = false

    @Flag(name: .long, help: "Also return the PDF bytes in base64 (with --json).")
    var inline = false

    @Option(name: .long, help: "Target tab identifier, such as t1. Defaults to the active tab.")
    var tab: String?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let params = PagePDFParams(
            session: session, tab: try CLIValidation.tabID(tab),
            outputPath: try output.map { path throws(ABError) in try CLIPaths.absolute(path, purpose: "PDF output") },
            landscape: landscape ? true : nil, background: background ? true : nil, inline: inline ? true : nil)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.pagePDF, params: params, as: PDFResult.self)
        }
        return try CommandOutput(result, text: "\(result.path) \(result.bytes) bytes")
    }
}
