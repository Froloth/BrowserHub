internal import ABChromium
public import ABCore
public import ABDaemon
public import ABProtocol
public import BrowserKit
internal import Darwin
internal import Foundation
internal import Synchronization

/// What the `automated_chrome` engine needs from the daemon. `HostedDaemon` provides it; tests use a fake.
public protocol AutomatedChromeBackend: Sendable {
    /// Runs one JSON-RPC command in process: navigation, tabs and sessions keep the router's policy, lease, journal
    /// and gate checks.
    func command(_ method: RPCMethod, _ params: [String: JSONValue]) async throws(ABError) -> JSONValue
    /// Opens `session` headless when it is not open.
    func openIfNeeded(session: SessionID) async throws(ABError)
    /// Refuses a page write while a person controls `session`.
    func admitPageWrite(session: SessionID) async throws(ABError)
    /// Fails with `human_required` when a gate is on the page after a write.
    func pauseAtGate(session: SessionID) async throws(ABError)
    /// Sends one CDP command of `CDPEngine` to the active tab of `session`.
    func pageCommand(
        session: SessionID, checkingLease: Bool, method: String, params: JSONValue
    ) async throws(ABError) -> JSONValue
    /// The requests recorded on the active tab of `session`, credentials masked.
    func networkRecords(session: SessionID) async throws(ABError) -> [NetworkRecord]
}

extension HostedDaemon: AutomatedChromeBackend {
    public func openIfNeeded(session: SessionID) async throws(ABError) {
        try await withActivePage(session: session, checkingLease: false) { _ async throws(ABError) in }
    }

    public func pageCommand(
        session: SessionID, checkingLease: Bool, method: String, params: JSONValue
    ) async throws(ABError) -> JSONValue {
        // Checked before the session's queue is reached, so a refused command costs no wait.
        try BrowserPage.validateHostedEngineCommand(method, params: params)
        return try await withActivePage(session: session, checkingLease: checkingLease) { page async throws(ABError) in
            try await page.hostedEngineCommand(method, params: params)
        }
    }

    public func networkRecords(session: SessionID) async throws(ABError) -> [NetworkRecord] {
        try await withActivePage(session: session, checkingLease: false) { page async throws(ABError) in
            try await page.networkRecords(NetworkFilter()).records
        }
    }
}

/// The `browser` tool's `automated_chrome` engine: BrowserKit's `CDPEngine` on the active tab of one automated Chrome
/// session. Page reads run in BrowserHub's isolated world and input goes through `Input.*`, as with `devtools`.
/// Sites can tell this Chrome is automated (`navigator.webdriver`, `HeadlessChrome`); every result says so.
public final class AutomatedChromeEngine: HostedEngine, Sendable {
    /// Actions that send input to the page itself. Navigation and tab actions run as router commands, which check
    /// the lease and the gate on their own.
    static let pageWrites: Set<String> = ["click", "fill", "key"]

    private let backend = Mutex<(any AutomatedChromeBackend)?>(nil)
    /// BrowserHub's isolated world per session, kept between calls. `CDPEngine` makes a new one when it is stale.
    private let worlds = Mutex<[String: IsolatedWorld]>([:])

    public init(backend: (any AutomatedChromeBackend)? = nil) {
        self.backend.withLock { $0 = backend }
    }

    /// Set once the daemon has started.
    func attach(_ started: any AutomatedChromeBackend) {
        backend.withLock { $0 = started }
    }

    public func resource(_ args: [String: Any]) -> String {
        AutomatedChrome.resource(session: args["session"] as? String ?? SessionID.default.rawValue)
    }

    public func engine(action: String, args: [String: Any]) throws -> any BrowserEngine {
        let transport = AutomatedChromeTransport(
            owner: self, backend: try currentBackend(), session: try Self.session(args),
            writes: Self.pageWrites.contains(action))
        let backend = transport.backend, session = transport.session
        if action != "quit" {
            try blocking { () async throws(ABError) in try await backend.openIfNeeded(session: session) }
        }
        if transport.writes {
            try blocking { () async throws(ABError) in try await backend.admitPageWrite(session: session) }
        }
        return CDPEngine(transport)
    }

    public func finished(action: String, args: [String: Any]) throws {
        guard Self.pageWrites.contains(action) else { return }
        let backend = try currentBackend(), session = try Self.session(args)
        try blocking { () async throws(ABError) in try await backend.pauseAtGate(session: session) }
    }

    public func label(_ args: [String: Any]) -> String? {
        let session = args["session"] as? String ?? SessionID.default.rawValue
        return "automated_chrome session \"\(session)\" (sites can tell it is automated: navigator.webdriver, HeadlessChrome)"
    }

    public func quitText(_ args: [String: Any]) -> String {
        "Closed automated_chrome session \"\(args["session"] as? String ?? SessionID.default.rawValue)\"."
    }

    func world(of session: SessionID) -> IsolatedWorld? {
        worlds.withLock { $0[session.rawValue] }
    }

    func setWorld(_ world: IsolatedWorld?, of session: SessionID) {
        worlds.withLock { $0[session.rawValue] = world }
    }

    private func currentBackend() throws -> any AutomatedChromeBackend {
        guard let started = backend.withLock({ $0 }) else {
            throw BrowserError(.browser, "The automated Chrome engine has not started yet. Retry.")
        }
        return started
    }

    private static func session(_ args: [String: Any]) throws -> SessionID {
        let name = args["session"] as? String ?? SessionID.default.rawValue
        do throws(ABError) {
            return try SessionID(name)
        } catch {
            throw BrowserError(.invalidRequest, "session \"\(name)\" is not a session name: \(error.message)")
        }
    }
}

/// One call's view of the session for `CDPEngine`.
final class AutomatedChromeTransport: CDPTransport {
    let owner: AutomatedChromeEngine
    let backend: any AutomatedChromeBackend
    let session: SessionID
    /// True for click, fill and key: every CDP command checks the lease again once the session's queue reaches it.
    let writes: Bool

    init(owner: AutomatedChromeEngine, backend: any AutomatedChromeBackend, session: SessionID, writes: Bool) {
        (self.owner, self.backend, self.session, self.writes) = (owner, backend, session, writes)
    }

    var world: IsolatedWorld? {
        get { owner.world(of: session) }
        set { owner.setWorld(newValue, of: session) }
    }
    var appName: String { "Automated Chrome" }
    var pid: pid_t? { nil }

    func cdp(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        let encoded = try JSONBridge.value(params)
        let backend = backend, session = session, checking = writes
        let reply = try blocking { () async throws(ABError) in
            try await backend.pageCommand(session: session, checkingLease: checking, method: method, params: encoded)
        }
        return JSONBridge.object(reply)
    }

    func requests() throws -> [[String: Any]] {
        let backend = backend, session = session
        let records = try blocking { () async throws(ABError) in try await backend.networkRecords(session: session) }
        return records.map { record in
            var row: [String: Any] = ["id": record.requestId, "method": record.method, "url": record.url]
            if let status = record.status { row["status"] = status }
            if let failed = record.errorText { row["failed"] = failed }
            if let type = record.resourceType { row["type"] = type }
            if let mime = record.mimeType { row["mime"] = mime }
            return row
        }
    }

    func tabs() throws -> String {
        let result = try command(.tabList, [:])
        let lines = (result["tabs"]?.arrayValue ?? []).map { tab in
            let id = tab["id"]?.stringValue ?? "", active = tab["active"] == .bool(true) ? " *" : ""
            return "\(id)\(active) \(tab["title"]?.stringValue ?? "") — \(tab["url"]?.stringValue ?? "")"
        }
        return "Tabs (id, * = the tab BrowserHub works on):\n" + lines.joined(separator: "\n")
    }

    func nav(_ action: String, _ argument: String) throws {
        switch action {
        case "open": _ = try command(.tabNew, ["url": .string(argument)])
        case "navigate": _ = try command(.pageOpen, ["url": .string(argument)])
        case "select_tab": _ = try command(.tabSwitch, ["tab": .string(argument)])
        case "close_tab": _ = try command(.tabClose, ["tab": .string(argument)])
        case "back": _ = try command(.pageBack, [:])
        case "forward": _ = try command(.pageForward, [:])
        case "reload": _ = try command(.pageReload, [:])
        default: throw BrowserError(.invalidRequest, "Unknown navigation \"\(action)\".")
        }
        // A new document or another tab: BrowserHub's world there is made again on the next read.
        world = nil
    }

    func quit() throws {
        _ = try command(.sessionClose, [:])
        world = nil
    }

    private func command(_ method: RPCMethod, _ params: [String: JSONValue]) throws -> JSONValue {
        var params = params
        params["session"] = .string(session.rawValue)
        let backend = backend, request = params
        return try blocking { () async throws(ABError) in try await backend.command(method, request) }
    }
}

/// Runs async daemon work from the plain thread that BrowserKit calls the engine on, and turns its error into the
/// `browser` tool's.
func blocking<T: Sendable>(_ work: @escaping @Sendable () async throws(ABError) -> T) throws -> T {
    let result: Result<T, ABError> = waitFor {
        do throws(ABError) {
            return .success(try await work())
        } catch {
            return .failure(error)
        }
    }
    switch result {
    case .success(let value): return value
    case .failure(let error): throw browserError(error)
    }
}

/// The `browser` tool's error for an engine error. The message keeps the engine's code and hint.
func browserError(_ error: ABError) -> BrowserError {
    let kind: BrowserError.Kind =
        switch error.code {
        case .invalidArguments: .invalidRequest
        case .timeout: .timeout
        case .busy: .busy
        case .sessionNotFound, .targetNotFound, .staleRef: .missingTab
        case .policyBlocked, .humanRequired, .profileInUse: .refused
        default: .browser
        }
    var message = error.message + " [\(error.code.rawValue)]"
    if let hint = error.hint { message += "\nhint: " + hint }
    return BrowserError(kind, message)
}

/// Converts between the tool's Foundation values and the engine's `JSONValue`.
enum JSONBridge {
    static func value(_ object: [String: Any]) throws -> JSONValue {
        guard JSONSerialization.isValidJSONObject(object),
            let data = try? JSONSerialization.data(withJSONObject: object),
            let value = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { throw BrowserError(.invalidRequest, "The CDP parameters are not JSON.") }
        return value
    }

    static func object(_ value: JSONValue) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(value),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }
}
