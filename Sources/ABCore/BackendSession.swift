// The shared contract of the independent backends of the agent browser plan (AB-04). Pure values: the daemon
// routes, the WebKit host and the tests use them; none of them does I/O.

/// An independent browser backend. It is chosen with the additive `backend` argument and is never an `engine` value.
public enum BackendKind: String, Sendable, CaseIterable, Codable {
    /// The automated Chrome session of the daemon, launched only from a pinned Chromium executable.
    case chromium
    /// A WKWebView hosted on the daemon's main run loop.
    case webkit

    public init(parsing raw: String) throws(ABError) {
        guard let kind = Self(rawValue: raw) else {
            throw ABError(.invalidArguments, "backend is \"chromium\" or \"webkit\", not \"\(raw)\"")
        }
        self = kind
    }
}

/// How a backend session is shown. It is fixed when the session opens; both backends default to `offscreen`.
public enum Presentation: String, Sendable, CaseIterable, Codable {
    /// A window on screen, which a person can take over.
    case visible
    /// A window that is never ordered in. Pages may report `visibilityState` "hidden" and refuse clicks.
    case offscreen

    public init(parsing raw: String) throws(ABError) {
        guard let value = Self(rawValue: raw) else {
            throw ABError(.invalidArguments, "presentation is \"visible\" or \"offscreen\", not \"\(raw)\"")
        }
        self = value
    }

    /// The presentation of a Chromium session: headless is offscreen, a window is visible.
    public init(headless: Bool) {
        self = headless ? .offscreen : .visible
    }

    /// Nil when `requested` is nil or equals the presentation an open `session` already has, else the refusal: an
    /// open session is never switched.
    public static func mismatch(requested: Self?, open: Self, backend: BackendKind, session: String) -> ABError? {
        guard let requested, requested != open else { return nil }
        return ABError(
            .invalidArguments, "\(backend.rawValue) session \(session) is \(open.rawValue), not \(requested.rawValue)",
            hint: "quit it first or use another session name")
    }
}

/// The storage of a backend session: a private context, removed with the session, or a named persistent profile.
/// Profiles are keyed by backend and name; a backend never reads another backend's profile.
public enum ProfileChoice: Sendable, Hashable {
    case privateContext
    case named(String)

    public static let privateName = "private"

    public init(parsing raw: String?) throws(ABError) {
        guard let raw, raw != Self.privateName else {
            self = .privateContext
            return
        }
        let allowed = raw.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
                true
            default: false
            }
        }
        guard (1...32).contains(raw.utf8.count), allowed else {
            throw ABError(
                .invalidArguments, "profile is \"private\" or 1-32 letters, digits, '-' or '_'",
                hint: "pick a profile name such as \"work\"")
        }
        guard !raw.lowercased().hasPrefix(Self.generatedPrefix) else {
            throw ABError(
                .invalidArguments, "profile names starting with \(Self.generatedPrefix) are generated for sessions",
                hint: "omit profile to use the session's own profile, or pick another name")
        }
        self = .named(raw)
    }

    /// The prefix of generated profile names. A name a person gives never starts with it, in any letter case.
    public static let generatedPrefix = "bh-auto-"

    /// The profile a backend session opens with when none is asked for: its own persistent profile,
    /// `bh-auto-` and the first 24 hex digits of the SHA-256 of the session name's UTF-8 bytes. The name is lower
    /// case, so sessions "Live" and "live" never share a folder on a case-insensitive volume, and it cannot be a
    /// profile someone created by hand.
    public static func sessionDefault(_ session: String) -> Self {
        .named(generatedPrefix + SHA256.digestHex(Array(session.utf8)).prefix(24))
    }

    public var name: String {
        switch self {
        case .privateContext: Self.privateName
        case .named(let name): name
        }
    }
}

/// The scope of the element numbers of one `page` read: backend, browser session, control generation and document. A
/// `ref` from another session or backend, from before a takeover or handback, or from an earlier document is refused
/// before anything is sent, even when the page itself did not change.
public struct BackendRef: Sendable, Hashable, CustomStringConvertible {
    public let backend: BackendKind
    public let session: String
    public let generation: String
    public let document: String

    public init(backend: BackendKind, session: String, generation: String, document: String) {
        (self.backend, self.session, self.generation, self.document) = (backend, session, generation, document)
    }

    /// Parses `backend/session/g<generation>/document`.
    public init(parsing raw: String) throws(ABError) {
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, !parts[1].isEmpty, parts[2].count > 1, parts[2].hasPrefix("g"), !parts[3].isEmpty,
            let kind = BackendKind(rawValue: parts[0])
        else {
            throw ABError(
                .invalidArguments, "ref \"\(raw)\" is not a page ref",
                hint: "use the ref line of the latest page result")
        }
        self.init(backend: kind, session: parts[1], generation: String(parts[2].dropFirst()), document: parts[3])
    }

    public var description: String { "\(backend.rawValue)/\(session)/g\(generation)/\(document)" }

    /// Nil when this ref belongs to `backend` and `session`; checked before any browser starts.
    public func scopeMismatch(backend: BackendKind, session: String) -> ABError? {
        guard self.backend != backend || self.session != session else { return nil }
        return ABError(
            .staleRef, "ref \(self) belongs to another session than \(backend.rawValue)/\(session)",
            hint: "read the page of this session and use its ref")
    }

    /// Nil when this ref belongs to `backend`, `session`, the current control generation and the document now read
    /// in it, else the refusal.
    public func mismatch(
        backend: BackendKind, session: String, generation currentGeneration: String?, currentDocument: String?
    ) -> ABError? {
        if let error = scopeMismatch(backend: backend, session: session) { return error }
        guard let currentGeneration, currentGeneration == generation else {
            return ABError(
                .staleRef, "ref \(self) was read before control of the session changed hands",
                hint: "read the page again and use the new ref")
        }
        guard let currentDocument, currentDocument == document else {
            return ABError(
                .staleRef, "ref \(self) belongs to an earlier document or an earlier read",
                hint: "read the page again and use the new ref")
        }
        return nil
    }
}

/// What a backend call did. The wire values reuse the `browser` tool's: `unverifiable` is the plan's unknown effect.
public enum ActionEffect: String, Sendable, Codable {
    case confirmed
    case refused
    case partial
    case unverifiable
}

/// Which `browser` actions write and which read private page content.
public enum BackendActions {
    /// Actions that change the page or the session.
    public static let writes: Set<String> = [
        "open", "navigate", "select_tab", "close_tab", "back", "forward", "reload", "click", "fill", "key", "js", "quit"
    ]
    /// Reads that can show what a person types while they control the page.
    public static let privateReads: Set<String> = [
        "page", "wait", "screenshot", "js", "cookies", "network", "response_body", "console"
    ]
    /// Actions that only exist on backend routes. `control` is refused on the MCP server.
    public static let backendOnly: Set<String> = ["capabilities", "control"]
}

/// Whether a backend can do an action, and under which condition.
public enum CapabilityStatus: Sendable, Equatable {
    case supported
    case conditional(String)
    case unsupported(String)

    public var label: String {
        switch self {
        case .supported: "supported"
        case .conditional(let condition): "conditional: " + condition
        case .unsupported(let reason): "unsupported: " + reason
        }
    }
}

/// The capability report of a backend. It states what this build implements, not what a run proved; the capability
/// ledger records evidence.
public enum BackendCapabilities {
    public static let actions = [
        "tabs", "open", "navigate", "select_tab", "close_tab", "back", "forward", "reload", "page", "click", "fill",
        "key", "wait", "js", "screenshot", "network", "response_body", "console", "cookies", "quit", "control"
    ]

    public static func status(_ action: String, backend: BackendKind, presentation: Presentation) -> CapabilityStatus {
        let input: Set = ["click", "fill", "key"]
        switch backend {
        case .chromium:
            switch action {
            case "console":
                return .unsupported("needs Runtime.enable, which pages can detect")
            case "control":
                return .conditional("terminal takeover through `browserctl tui` or `browser control`")
            default:
                return .supported
            }
        case .webkit:
            switch action {
            case "network", "response_body":
                return .unsupported("WKWebView has no network inspection")
            case "console":
                return .unsupported("reading console messages needs a hook in the page")
            case _ where input.contains(action) && presentation == .offscreen:
                return .conditional("the page must report visibilityState \"visible\"; offscreen pages may not")
            case "control" where presentation == .offscreen:
                return .conditional("takeover shows the offscreen window")
            default:
                return .supported
            }
        }
    }

    public static func report(backend: BackendKind, presentation: Presentation) -> [(String, CapabilityStatus)] {
        actions.map { ($0, status($0, backend: backend, presentation: presentation)) }
    }
}

/// Who may act in one WebKit session, and the generation of its element numbers. A pure state machine: the host
/// checks it when a call is admitted and again right before each input event.
///
/// ```
/// agent ──take(owner)──▶ human(owner) ──release(owner)──▶ agent      (each arrow: generation + 1)
/// ```
public struct BackendControl: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case agent
        case human(owner: String)
    }

    public private(set) var state: State = .agent
    /// Grows at every takeover and handback. Element numbers and writes that arrived under an earlier generation
    /// are refused, so nothing a caller meant before a handoff runs after it.
    public private(set) var generation = 0

    public init() {}

    public var isHuman: Bool {
        if case .human = state { return true }
        return false
    }

    /// A person takes control. Returns false when `owner` already holds it.
    @discardableResult
    public mutating func take(owner: String) throws(ABError) -> Bool {
        switch state {
        case .agent:
            state = .human(owner: owner)
            generation += 1
            return true
        case .human(let current):
            guard current == owner else { throw Self.heldByAnother(current) }
            return false
        }
    }

    /// Returns control to the agent. Only the owner releases, unless `force` (a terminal recovery, never MCP).
    public mutating func release(owner: String, force: Bool = false) throws(ABError) {
        switch state {
        case .agent:
            throw ABError(.invalidArguments, "the agent already controls the session", hint: "take control first")
        case .human(let current):
            guard force || current == owner else { throw Self.heldByAnother(current) }
            state = .agent
            generation += 1
        }
    }

    /// Nil when `action` may run now, else its refusal. A person's control refuses writes and private reads.
    public func admission(of action: String, session: String) -> ABError? {
        guard case .human(let owner) = state else { return nil }
        let write = BackendActions.writes.contains(action), read = BackendActions.privateReads.contains(action)
        guard write || read else { return nil }
        return ABError(
            .humanRequired,
            "\(owner) controls session \(session); \(write ? "agent input" : "reading the page") is refused",
            hint: "wait for the person to hand back control, then read the page again", retryable: true)
    }

    /// Nil when a write that arrived at `arrival` may still run, else its refusal: a handoff happened in between.
    public func intentionCheck(arrival: Int, action: String, session: String) -> ABError? {
        guard arrival != generation, BackendActions.writes.contains(action) else { return nil }
        return ABError(
            .staleRef, "control of session \(session) changed while this \(action) waited; it was not sent",
            hint: "read the page again and decide anew")
    }

    private static func heldByAnother(_ owner: String) -> ABError {
        ABError(
            .humanRequired, "\(owner) holds control of this session",
            hint: "the holder hands back; a terminal can recover with `control release --force`")
    }
}
