import ABClient
import ABCore
import ABProtocol
import ArgumentParser

/// `request-human`: the agent asks for a person.
struct RequestHumanCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "request-human",
        abstract: CommandCatalog.descriptor(for: .controlRequestHuman).summary,
        discussion: "The session keeps running. Wait for the person with `froloth-browser wait --for human-done`."
    )
    static let commandName = "request-human"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Why a person is needed. Shown to the person; do not put secrets here.")
    var reason: String?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let params = ControlRequestHumanParams(session: session, reason: reason)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.controlRequestHuman, params: params, as: ControlStatusResult.self)
        }
        return try CommandOutput(result, text: ControlText.status(result))
    }
}

/// `takeover`: a person takes control of the session.
struct TakeoverCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "takeover",
        abstract: CommandCatalog.descriptor(for: .controlTakeover).summary,
        discussion: """
            While a person has control, commands of other clients that change the session wait and then \
            fail with exit code 7. Return control with `froloth-browser handback`.
            """
    )
    static let commandName = "takeover"
    @OptionGroup var options: GlobalOptions

    @Flag(name: .long, help: "Relaunch a headless session with a browser window, keeping cookies and tabs.")
    var headed = false

    @Option(name: .long, help: "Owner token of the person. Defaults to \"cli\"; handback must name the same one.")
    var owner: String?

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let params = ControlTakeoverParams(
            session: session, owner: try ControlText.owner(owner), headed: headed ? true : nil)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.controlTakeover, params: params, as: ControlTakeoverResult.self)
        }
        var text = result.changed ? "a person controls \(session)" : "already under your control: \(session)"
        text += result.relaunched ? " (relaunched headed)" : ""
        return try CommandOutput(result, text: text)
    }
}

/// `handback`: control returns to the agent.
struct HandbackCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "handback",
        abstract: CommandCatalog.descriptor(for: .controlHandback).summary,
        discussion: "Element refs from before the takeover are gone afterwards: run `snapshot` again."
    )
    static let commandName = "handback"
    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Owner token given at takeover. Defaults to \"cli\".")
    var owner: String?

    @Flag(name: .long, help: "Release the lease whoever holds it, to recover one left behind.")
    var force = false

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        let session = try options.sessionID(environment: context.environment)
        let params = ControlHandbackParams(
            session: session, owner: try ControlText.owner(owner), force: force ? true : nil)
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.controlHandback, params: params, as: ControlHandbackResult.self)
        }
        let moved = result.urlChanged ? "url changed" : "url unchanged"
        return try CommandOutput(result, text: "the agent controls \(session) again (\(moved))")
    }
}

/// `wait --for human-done`.
extension WaitCommand {
    static let humanDone = "human-done"

    func waitForHumanDone(session: SessionID, context: CommandContext) async throws(ABError) -> CommandOutput {
        guard target == nil, state == nil, text == nil, url == nil, !load, fn == nil, !download, saveAs == nil,
            tab == nil
        else {
            throw ABError(.invalidArguments, "--for human-done cannot be combined with other wait conditions")
        }
        let params = ControlWaitParams(session: session, timeoutMs: try CLIValidation.timeoutMs(timeoutMs))
        let result = try await CLIValidation.withExistingSession(session, in: context) { connection throws(ABError) in
            try await connection.call(.controlWaitHumanDone, params: params, as: ControlWaitResult.self)
        }
        guard result.waited else {
            return try CommandOutput(result, text: "the agent already controls \(session)")
        }
        let moved = result.urlChanged.map { $0 ? " (url changed)" : " (url unchanged)" } ?? ""
        return try CommandOutput(result, text: "human done; the agent controls \(session) again\(moved)")
    }
}

enum ControlText {
    static func owner(_ raw: String?) throws(ABError) -> ControlOwner? {
        try raw.map { token throws(ABError) in try ControlOwner(token) }
    }

    static func status(_ result: ControlStatusResult) -> String {
        switch result.state {
        case .agentControl:
            return "the agent controls \(result.session)"
        case .handoffRequested:
            let why = result.reasonText.map { ": \($0)" } ?? result.gate.map { ": \($0.kind.rawValue) gate" } ?? ""
            return "a person was asked to take over \(result.session)\(why)"
        case .humanControl:
            return "a person controls \(result.session)"
        }
    }
}
