import ABClient
import ABCore
import ABProtocol
import ArgumentParser
import Foundation

enum CLIValidation {
    static func tabID(_ raw: String?) throws(ABError) -> TabID? {
        guard let raw else { return nil }
        return try TabID(parsing: raw)
    }
    static func timeoutMs(_ value: Int?) throws(ABError) -> Int? {
        guard let value else { return nil }
        guard (1...600_000).contains(value) else {
            throw ABError(.invalidArguments, "timeout-ms must be between 1 and 600000")
        }
        return value
    }

    static func generation(_ value: Int?) throws(ABError) -> Int? {
        guard let value else { return nil }
        guard value >= 1 else {
            throw ABError(.invalidArguments, "gen must be at least 1")
        }
        return value
    }

    static func snapshotMode(_ raw: String?) throws(ABError) -> SnapshotMode? {
        guard let raw else { return nil }
        guard let mode = SnapshotMode(rawValue: raw) else {
            throw ABError(.invalidArguments, "invalid snapshot mode \(raw)", hint: "use interactive, full, or text")
        }
        return mode
    }

    static func mouseButton(_ raw: String?) throws(ABError) -> MouseButton? {
        guard let raw else { return nil }
        guard let button = MouseButton(rawValue: raw) else {
            throw ABError(.invalidArguments, "invalid mouse button \(raw)", hint: "use left, middle, or right")
        }
        return button
    }

    static func waitState(_ raw: String?) throws(ABError) -> TargetWaitState? {
        guard let raw else { return nil }
        guard let state = TargetWaitState(rawValue: raw) else {
            throw ABError(
                .invalidArguments, "invalid wait state \(raw)",
                hint: "use visible, attached, hidden, or detached")
        }
        return state
    }

    static func property(_ raw: String) throws(ABError) -> PageProperty {
        guard let prop = PageProperty(rawValue: raw) else {
            throw ABError(
                .invalidArguments, "unknown property \(raw)",
                hint: "use url, title, text, value, html, attr, or count")
        }
        return prop
    }

    static func withExistingSession<Result: Sendable>(
        _ session: SessionID,
        in context: CommandContext,
        _ body: (DaemonConnection) async throws(ABError) -> Result
    ) async throws(ABError) -> Result {
        guard let result = try await context.daemonIfRunning(body) else {
            throw ABError(
                .sessionNotFound,
                "no session named \(session)",
                hint: "run `froloth-browser open <url>` or `froloth-browser session open`",
                details: ["session": .string(session.rawValue)]
            )
        }
        return result
    }

    static func actionText(_ verb: String, result: ActionResult) -> String {
        var line = "\(verb) gen=\(result.generation)"
        if result.navigated { line += " navigated" }
        if result.domChanged { line += " changed" }
        if let openedTab = result.openedTab { line += " opened=\(openedTab)" }
        line += " \(result.url)"
        line += dialogText(result.dialog)
        if let snapshot = result.snapshot {
            return line + "\n" + SnapshotRenderer.text(snapshot)
        }
        return line
    }

    static func navigationText(_ result: PageNavigationResult) -> String {
        let state = result.navigated ? "navigated" : "unchanged"
        return "\(state) gen=\(result.generation) \(result.url) \"\(result.title)\"" + dialogText(result.dialog)
    }

    /// A second line naming a dialog that blocks the page, or nothing.
    static func dialogText(_ dialog: PendingDialog?) -> String {
        guard let dialog else { return "" }
        let prefix = "\ndialog \(dialog.kind.rawValue) \"\(dialog.message)\""
        return prefix + " (run `froloth-browser dialog accept` or `dismiss`)"
    }
}
