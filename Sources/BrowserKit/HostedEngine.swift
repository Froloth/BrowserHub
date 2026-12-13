import Foundation

/// An engine that the daemon's extension adds to the `browser` tool, such as `automated_chrome`. BrowserKit knows it
/// only by name: the extension owns its browser and serializes its own calls, so the daemon's shared engine lock does
/// not cover it.
public protocol HostedEngine: AnyObject {
    /// The queue resource that a write action of this call takes, for example "browser:automated_chrome/default".
    func resource(_ args: [String: Any]) -> String
    /// The engine for one call. Throws before anything is sent when the call may not run, for example while a person
    /// controls the browser.
    func engine(action: String, args: [String: Any]) throws -> BrowserEngine
    /// Runs after `action` succeeded. Throws when the page now waits for a person (a CAPTCHA or a human check).
    func finished(action: String, args: [String: Any]) throws
    /// A line put before every result of this engine, or nil.
    func label(_ args: [String: Any]) -> String?
    /// The text of a successful `quit`.
    func quitText(_ args: [String: Any]) -> String
    /// A token of the session's control state when a call arrives, before it waits for its turn. `engine` gets it
    /// back as `_arrival` and refuses a write when control changed hands in between.
    func arrival(_ args: [String: Any]) -> String?
    /// Runs an action that only this engine has, such as `capabilities` or `control`, or returns nil.
    func perform(action: String, args: [String: Any]) throws -> String?
    /// The control generation of the session now: it changes at every takeover and handback. Nil when unknown.
    func generation(_ args: [String: Any]) -> String?
    /// The ref line of a `page` read of `document` under `generation`, or nil.
    func pageRef(_ args: [String: Any], generation: String?, document: String) -> String?
    /// Throws when `ref` does not name this session, its current generation and the document now read in it. With
    /// a nil `document` only the backend and session are checked, before any browser starts.
    func checkRef(_ ref: String, generation: String?, document: String?, args: [String: Any]) throws
    /// Facts added to the structured result of every call, such as the backend and the session.
    func structured(_ args: [String: Any]) -> [String: Any]
    /// The open browser sessions of a backend route, for the menu. Never page content. Not called on the main thread.
    func sessionRows() -> [BackendSessionRow]
}

/// One open browser session of a backend route as the menu shows it.
public struct BackendSessionRow: Equatable, Sendable {
    public let backend: String
    public let session: String
    /// Presentation and profile, for example "visible · private".
    public let detail: String
    /// The person who controls the session, or nil while the agent does.
    public let person: String?
    public init(backend: String, session: String, detail: String, person: String?) {
        (self.backend, self.session, self.detail, self.person) = (backend, session, detail, person)
    }
}

public extension HostedEngine {
    func arrival(_ args: [String: Any]) -> String? { nil }
    func perform(action: String, args: [String: Any]) throws -> String? { nil }
    func generation(_ args: [String: Any]) -> String? { nil }
    func pageRef(_ args: [String: Any], generation: String?, document: String) -> String? { nil }
    func checkRef(_ ref: String, generation: String?, document: String?, args: [String: Any]) throws {}
    func structured(_ args: [String: Any]) -> [String: Any] { [:] }
    func sessionRows() -> [BackendSessionRow] { [] }
}

/// The hosted engine name of a backend route: `backend:chromium` or `backend:webkit`.
public func backendEngineName(_ backend: String) -> String { "backend:" + backend }

/// The engine name of one call: the backend route when `backend` is set, else `engine` (default apple_events). Throws,
/// before any engine, host approval or browser is consulted, for a `backend` that is not "chromium" or "webkit" (also
/// null or a number), for `backend` together with `engine`, for an `engine` that is not a string, and for an internal
/// `backend:` name sent as `engine`.
public func resolvedEngineName(_ args: [String: Any]) throws -> String {
    if let raw = args["backend"] {
        guard let backend = raw as? String, ["chromium", "webkit"].contains(backend) else {
            throw BrowserError(.invalidRequest, "backend is \"chromium\" or \"webkit\".", code: "invalid_arguments")
        }
        guard args["engine"] == nil else {
            throw BrowserError(.invalidRequest, "Set either backend or engine, not both.", code: "invalid_arguments")
        }
        return backendEngineName(backend)
    }
    guard let raw = args["engine"] else { return "apple_events" }
    guard let engine = raw as? String else {
        throw BrowserError(.invalidRequest, "engine must be a string.", code: "invalid_arguments")
    }
    guard !engine.lowercased().hasPrefix("backend:") else {
        throw BrowserError(.invalidRequest, "\"\(engine)\" is not an engine; use backend.", code: "invalid_arguments")
    }
    return engine
}

/// The backend a launcher chose for calls that name neither `engine` nor `backend`: `BROWSERHUB_DEFAULT_BACKEND` is
/// "chromium" or "webkit", or "required" to refuse such calls. Unset keeps the legacy default (apple_events).
public func applyingDefaultBackend(_ args: [String: Any], environment: [String: String]) throws -> [String: Any] {
    guard args["engine"] == nil, args["backend"] == nil,
          let choice = environment["BROWSERHUB_DEFAULT_BACKEND"], !choice.isEmpty else { return args }
    switch choice {
    case "chromium", "webkit":
        var out = args
        out["backend"] = choice
        return out
    case "required":
        throw BrowserError(.invalidRequest, "This BrowserHub launcher needs an explicit backend (\"chromium\" or \"webkit\").", code: "invalid_arguments")
    default:
        throw BrowserError(.invalidRequest, "BROWSERHUB_DEFAULT_BACKEND is \"chromium\", \"webkit\" or \"required\".", code: "invalid_arguments")
    }
}

/// The `browserctl browser` options that take no value: `--read`, `--force` and `--headed` stand for `true`.
public let commandLineFlags: Set<String> = ["read", "force", "headed"]

/// The `browser` tool arguments of one command-line call or `--batch` line. Internal (`_…`) keys are dropped. A call
/// that names neither `backend` nor `engine` takes the `--backend` or `--engine` flag, else the launcher's
/// `BROWSERHUB_DEFAULT_BACKEND`, else the legacy default. The call is marked as a terminal's, which may take or release
/// control. Throws when the call or the default refuses it.
public func commandLineArguments(_ arguments: [String: Any], backendFlag: String?, engineFlag: String?,
                                 environment: [String: String]) throws -> [String: Any] {
    var args = arguments.filter { !$0.key.hasPrefix("_") }
    if backendFlag != nil, args["engine"] != nil {
        throw BrowserError(.invalidRequest, "This call names an engine, but --backend was given.", code: "invalid_arguments")
    }
    if args["engine"] == nil, args["backend"] == nil {
        if let backendFlag { args["backend"] = backendFlag }
        else if let engineFlag { args["engine"] = engineFlag }
        else { args = try applyingDefaultBackend(args, environment: environment) }
    }
    _ = try resolvedEngineName(args)
    args["_interface"] = "terminal"
    return args
}
