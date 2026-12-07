// `agent-browser` does not depend on `ABChromium` yet, so this file is compiled out until it does.
// To enable it: add "ABChromium" to the `agent-browser` target dependencies in Package.swift, delete the
// `#if AB_INSTALL_COMMAND` guard below, and list `InstallCommand.self` in `Root.configuration.subcommands`.
#if AB_INSTALL_COMMAND

import ABChromium
import ABCore
import ABSystem
import ArgumentParser

/// `agent-browser install`: manages the pinned Chrome for Testing that `BrowserLocator` prefers.
/// It never talks to the daemon.
struct InstallCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Install, inspect or remove the managed Chrome for Testing browser."
    )
    static let commandName = "install"

    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Release channel: Stable (default), Beta, Dev or Canary.")
    var channel: String?

    @Option(name: .long, help: "Exact Chrome version, such as 131.0.6778.85. Excludes --channel.")
    var version: String?

    @Option(
        name: .customLong("manifest-url"),
        help: "Manifest to read instead of Google's. Defaults to $AGENT_BROWSER_CFT_MANIFEST_URL.")
    var manifestURL: String?

    @Option(name: .long, help: "Expected SHA-256 of the archive. The install fails when it differs.")
    var sha256: String?

    @Flag(name: .long, help: "Show the installed browser and exit.")
    var status = false

    @Flag(name: .long, help: "Delete the managed browser and exit.")
    var remove = false

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let paths = try AppPaths.resolve(environment: context.environment, userHome: CurrentProcess.userHomeDirectory)
        let installer = BrowserInstaller(paths: paths, environment: context.environment)
        if status || remove {
            guard !(status && remove), channel == nil, version == nil, manifestURL == nil, sha256 == nil else {
                throw ABError(.invalidArguments, "--status and --remove take no other option and exclude each other")
            }
            return status ? try describeStatus(installer.status()) : try describeRemoval(installer.remove())
        }
        let request = try InstallRequest(
            version: version, channel: channel, manifestURL: manifestURL, expectedSHA256: sha256)
        let outcome = try await installer.install(request)
        let record = outcome.record
        let verb = outcome.reused ? "already installed" : "installed" + (outcome.verified ? " (sha256 verified)" : "")
        return try CommandOutput(
            outcome, text: "\(verb) Chrome for Testing \(record.version) at \(record.executablePath)")
    }

    private func describeStatus(_ status: InstallStatus) throws(ABError) -> CommandOutput {
        guard let record = status.record else {
            return try CommandOutput(status, text: "no managed browser installed")
        }
        let suffix = status.executable ? "" : " (binary missing; run `agent-browser install`)"
        let summary = "Chrome for Testing \(record.version) \(record.platform.rawValue) at \(record.executablePath)"
        return try CommandOutput(status, text: summary + suffix)
    }

    private func describeRemoval(_ outcome: RemoveOutcome) throws(ABError) -> CommandOutput {
        let text = outcome.removed ? "removed the managed browser" : "no managed browser installed"
        return try CommandOutput(outcome, text: text)
    }
}

#endif
