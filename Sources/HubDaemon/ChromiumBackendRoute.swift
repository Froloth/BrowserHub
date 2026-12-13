internal import ABChromium
internal import ABCore
internal import ABDaemon
internal import ABProtocol
internal import ABWebKit
public import BrowserKit
internal import Darwin
internal import Foundation
internal import Synchronization

/// `backend: "chromium"`: the automated Chrome session of the same name, on the same queue resource and control
/// lease, launched only from a pinned Chromium (`BROWSERHUB_AUTOMATED_CHROME`, or BrowserHub's managed copy). It never
/// falls back to an installed Chrome. Writes and private reads are refused at once while a person controls the
/// session, and a write is refused when the lease changed hands after it arrived.
public final class ChromiumBackendRoute: HostedEngine, Sendable {
    private let chrome: AutomatedChromeEngine
    private let environment: [String: String]
    private let home: String

    init(chrome: AutomatedChromeEngine, environment: [String: String], home: String) {
        (self.chrome, self.environment, self.home) = (chrome, environment, home)
    }

    public func resource(_ args: [String: Any]) -> String {
        AutomatedChrome.resource(session: (try? BackendArguments.session(args).rawValue) ?? SessionID.default.rawValue)
    }

    public func arrival(_ args: [String: Any]) -> String? {
        guard let session = try? BackendArguments.session(args), let backend = try? chrome.currentBackend() else {
            return nil
        }
        return (try? blocking { () async in await backend.leaseEpoch(session: session) })
            .map { String($0.epoch) }
    }

    private static let pinHint =
        "Set BROWSERHUB_AUTOMATED_CHROME for the daemon (docs/AGENT_SETUP.md, scripts/provision-chromium.py)."

    /// The pinned executable, or the refusal: a system Chrome is never used on this route.
    func pinnedExecutable() throws -> BrowserExecutable {
        let executable: BrowserExecutable
        do throws(ABError) {
            executable = try BrowserLocator.locate(explicitPath: nil, environment: environment, home: home) { path in
                FileManager.default.isExecutableFile(atPath: path)
            }
        } catch {
            throw BrowserError(
                .refused, "No pinned Chromium: \(error.message). " + Self.pinHint,
                code: "browser_not_found")
        }
        guard executable.source != .system else {
            throw BrowserError(
                .refused,
                "The chromium backend uses only a pinned Chromium; \(executable.path) is an installed browser. "
                    + Self.pinHint,
                code: "browser_not_found")
        }
        return executable
    }

    public func engine(action: String, args: [String: Any]) throws -> any BrowserEngine {
        let session = try BackendArguments.session(args)
        let profile = try BackendArguments.profile(args), presentation = try BackendArguments.presentation(args)
        let pinned = try pinnedExecutable()
        let backend = try chrome.currentBackend()
        let lease = try blocking { () async in await backend.leaseEpoch(session: session) }
        let write = BackendActions.writes.contains(action)
        if lease.human, write || BackendActions.privateReads.contains(action) {
            throw BrowserError(
                .refused,
                "A person controls session \(session); \(write ? "agent input" : "reading the page") is refused. "
                    + "Wait for the handback, then read the page again.",
                code: "human_required")
        }
        var expected: UInt64?
        if write {
            if let arrival = (args["_arrival"] as? String).flatMap(UInt64.init), arrival != lease.epoch {
                throw BrowserError(
                    .refused,
                    "Control of session \(session) changed hands while this \(action) waited; nothing was sent. "
                        + "Read the page again.",
                    code: "stale_ref")
            }
            expected = lease.epoch
        }
        try verifyOrOpen(
            session, profile: profile, presentation: presentation, pinned: pinned,
            opens: action != "quit" && action != "tabs")
        return try chrome.engine(action: action, args: args, expectedEpoch: expected)
    }

    /// Refuses an open `session` that runs another browser than the pinned one (for example one an `automated_chrome`
    /// call started from an installed Chrome, or an attached browser) or another profile. Opens a missing session with
    /// the profile and presentation asked for: by default its own persistent profile, headless.
    private func verifyOrOpen(
        _ session: SessionID, profile: ProfileChoice?, presentation: Presentation?, pinned: BrowserExecutable,
        opens: Bool
    ) throws {
        let backend = try chrome.currentBackend()
        let listed = try blocking { () async throws(ABError) in try await backend.command(.sessionList, [:]) }
        let open = listed["sessions"]?.arrayValue?.first { $0["id"]?.stringValue == session.rawValue }
        if let open {
            let pid = open["browser"]?["pid"]?.intValue.map { Int32($0) } ?? 0
            let running = Self.executablePath(of: pid)
            guard let running, Self.samePath(running, pinned.path) else {
                throw BrowserError(
                    .refused,
                    "chromium session \(session) runs \(running ?? "a browser BrowserHub did not start"), "
                        + "not the pinned \(pinned.path); nothing was sent. "
                        + "Quit it with engine automated_chrome or use another session.",
                    code: "browser_not_found")
            }
            let shown = Presentation(headless: open["browser"]?["headless"] == .bool(true))
            let refusal = Presentation.mismatch(
                requested: presentation, open: shown, backend: .chromium, session: session.rawValue)
            if let refusal { throw browserError(refusal) }
            let current = open["profile"]?.stringValue ?? ProfileChoice.privateName
            if let profile, profile.name != current {
                throw BrowserError(
                    .invalidRequest,
                    "chromium session \(session) uses profile \(current); quit it first or use another session.",
                    code: "invalid_arguments")
            }
            return
        }
        guard opens else { return }
        var params: [String: JSONValue] = ["session": .string(session.rawValue)]
        if case .named(let name) = profile ?? .sessionDefault(session.rawValue) { params["profile"] = .string(name) }
        if let presentation { params["headless"] = .bool(presentation == .offscreen) }
        _ = try blocking { [params] () async throws(ABError) in try await backend.command(.sessionOpen, params) }
    }

    public func finished(action: String, args: [String: Any]) throws {
        try chrome.finished(action: action, args: args)
    }

    /// The executable of a running process, or nil.
    static func executablePath(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * 1024)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(bytes: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8)
    }

    static func samePath(_ lhs: String, _ rhs: String) -> Bool {
        let resolved = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        return resolved(lhs) == resolved(rhs)
    }

    public func perform(action: String, args: [String: Any]) throws -> String? {
        let session = try BackendArguments.session(args)
        switch action {
        case "capabilities":
            let presentation = try BackendArguments.presentation(args) ?? .offscreen
            return BackendArguments.capabilities(.chromium, presentation: presentation)
        case "control":
            return try control(args, session: session)
        default:
            return nil
        }
    }

    /// `control take|release|status`: the lease command of the daemon, and what it tells the person.
    private func control(_ args: [String: Any], session: SessionID) throws -> String {
        // Without --owner, the owner of `browserctl takeover` and `handback` ("cli"), so both release each other.
        let request = try BackendArguments.control(args, defaultOwner: "cli")
        let backend = try chrome.currentBackend()
        var params: [String: JSONValue] = ["session": .string(session.rawValue), "owner": .string(request.owner)]
        let method: RPCMethod
        switch request.op {
        case "take":
            method = .controlTakeover
            // Only on the person's word: a relaunch with a window loads every page again.
            if request.headed { params["headed"] = .bool(true) }
        case "release":
            method = .controlHandback
            if request.force { params["force"] = .bool(true) }
        default:
            method = .controlStatus
            params["owner"] = nil
        }
        let reply = try blocking { [params] () async throws(ABError) in try await backend.command(method, params) }
        let state = reply["state"]?.stringValue ?? reply["control"]?.stringValue ?? "unknown"
        switch request.op {
        case "take" where request.headed:
            return Self.headedTakeText(owner: request.owner, session: session, state: state, reply: reply)
        case "take":
            return "\(request.owner) controls chromium session \(session) (\(state)). "
                + "Agent input and page reads are refused until handback. "
                + "Use the same page with `browserctl tui --session \(session)`; the browser is not relaunched. "
                + "A window needs a session opened with --presentation visible: a relaunch loses unsent input, "
                + "so only after the draft is sent or saved, quit and reopen it explicitly."
        case "release":
            return "Control of chromium session \(session) is back with the agent (\(state)). "
                + "The agent reads the page again before input."
        default: return "chromium session \(session): \(state)."
        }
    }

    /// What `control take` with `headed` tells the person: whether BrowserHub's own Chromium now has a window, and
    /// how to hand the session back.
    private static func headedTakeText(owner: String, session: SessionID, state: String, reply: JSONValue) -> String {
        let window =
            if reply["relaunched"] == .bool(true) {
                "BrowserHub's own Chromium was relaunched with a window, with the same cookies and tabs; "
                    + "the pages were loaded again, so text typed into a form but not sent is gone. "
            } else if reply["headless"] == .bool(false) {
                "The session already has a window; nothing was relaunched. "
            } else {
                "The session has no window. "
            }
        return "\(owner) controls chromium session \(session) (\(state)). "
            + "Agent input and page reads are refused until handback. " + window
            + "Hand back with `browserctl browser --backend chromium --session \(session) control release`."
    }

    public func generation(_ args: [String: Any]) -> String? { arrival(args) }

    public func pageRef(_ args: [String: Any], generation: String?, document: String) -> String? {
        guard let name = try? BackendArguments.session(args).rawValue, let generation else { return nil }
        return BackendRef(backend: .chromium, session: name, generation: generation, document: document).description
    }

    public func checkRef(_ ref: String, generation: String?, document: String?, args: [String: Any]) throws {
        try BackendArguments.checkRef(ref, backend: .chromium, generation: generation, document: document, args: args)
    }

    public func structured(_ args: [String: Any]) -> [String: Any] {
        var info: [String: Any] = ["backend": "chromium"]
        if let name = try? BackendArguments.session(args).rawValue { info["session"] = name }
        return info
    }

    /// Every automated Chrome session: the chromium backend and `automated_chrome` share them.
    public func sessionRows() -> [BackendSessionRow] {
        guard let backend = try? chrome.currentBackend(),
            let listed = try? blocking({ () async throws(ABError) in try await backend.command(.sessionList, [:]) })
        else { return [] }
        return (listed["sessions"]?.arrayValue ?? []).compactMap { info -> BackendSessionRow? in
            guard let name = info["id"]?.stringValue, let session = try? SessionID(name) else { return nil }
            let lease = try? blocking { () async in await backend.leaseEpoch(session: session) }
            let headless = info["browser"]?["headless"] == .bool(true)
            return BackendSessionRow(
                backend: "chromium", session: name,
                detail: (headless ? "headless" : "headed") + " · "
                    + (info["profile"]?.stringValue ?? ProfileChoice.privateName),
                person: lease?.human == true ? "terminal" : nil)
        }
    }

    public func label(_ args: [String: Any]) -> String? {
        let session = (try? BackendArguments.session(args).rawValue) ?? SessionID.default.rawValue
        let path = (try? pinnedExecutable().path) ?? "?"
        return "chromium session \"\(session)\" (pinned \(path); no extension; "
            + "sites can tell it is automated: navigator.webdriver, HeadlessChrome)"
    }

    public func quitText(_ args: [String: Any]) -> String {
        "Closed chromium session \"\((try? BackendArguments.session(args).rawValue) ?? SessionID.default.rawValue)\"."
    }
}
