/// The kinds of session events, in the order of the session lifecycle.
public enum SessionEventKind: String, Sendable, Codable, CaseIterable {
    case sessionOpened
    case sessionClosed
    case sessionRelaunched
    case tabOpened
    case tabSwitched
    case tabClosed
    case navigated
    case dialogOpened
    case dialogClosed
    case actionCompleted
    case consoleAdded
    case networkRecorded
    /// Control of the session was offered to a person: by the agent, by a detected gate, or by a person.
    case controlRequested = "control.requested"
    /// A person took control of the session.
    case controlTaken = "control.taken"
    /// Control went back to the agent. The event carries `urlChanged` and nothing else about the page.
    case controlReleased = "control.released"
    /// A person acted on the page. `text` is a redacted summary, never what was typed.
    case humanInput = "control.humanInput"

    /// Parses a comma-separated list such as `navigated,consoleAdded`. Empty items are ignored.
    public static func parseList(_ text: String) throws(ABError) -> Set<Self> {
        var kinds: Set<Self> = []
        for item in text.split(separator: ",") {
            let name = String(item).trimmingSpaces()
            guard let kind = Self(rawValue: name) else {
                throw ABError(
                    .invalidArguments, "unknown event kind \(String(name.prefix(32)))",
                    hint: "use one of: " + allCases.map(\.rawValue).joined(separator: ", "))
            }
            kinds.insert(kind)
        }
        return kinds
    }
}

/// One thing that happened in a session, numbered in the order the daemon saw it.
///
/// `seq` grows by one per event of a session and never repeats while the daemon runs, so a reader that
/// remembers the last `seq` it saw can ask for everything after it. Fields that do not apply to a kind
/// are nil. Network records in events always have their sensitive headers redacted.
public struct SessionEvent: Sendable, Equatable, Codable {
    public var seq: UInt64
    /// Milliseconds since 1970 when the daemon recorded the event.
    public var timestampMs: Int64
    public var session: SessionID
    public var kind: SessionEventKind
    public var tab: TabID?
    public var url: String?
    public var title: String?
    /// The command of `actionCompleted`, the message of `dialogOpened`, or the mode change of
    /// `sessionRelaunched`.
    public var text: String?
    /// The browser mode, for `sessionOpened` and `sessionRelaunched`.
    public var headless: Bool?
    public var dialog: PendingDialog?
    public var console: ConsoleEntry?
    public var network: NetworkRecord?
    /// The gate of a `control.requested` event that gate detection caused.
    public var gate: GateInfo?
    /// For `control.released`: whether the active tab is somewhere else than at takeover. The URLs
    /// themselves are not in the event.
    public var urlChanged: Bool?

    /// An event without its number and time; `SessionEventHub` assigns those.
    public init(_ kind: SessionEventKind, session: SessionID, tab: TabID? = nil) {
        self.seq = 0
        self.timestampMs = 0
        self.session = session
        self.kind = kind
        self.tab = tab
    }
}

/// Which events a reader wants: those after `since`, of the given kinds (every kind when empty).
public struct SessionEventFilter: Sendable, Equatable {
    public var since: UInt64
    public var kinds: Set<SessionEventKind>

    public init(since: UInt64 = 0, kinds: Set<SessionEventKind> = []) {
        self.since = since
        self.kinds = kinds
    }

    public func matches(_ event: SessionEvent) -> Bool {
        event.seq > since && (kinds.isEmpty || kinds.contains(event.kind))
    }
}

/// Limits of the session event log.
public enum SessionEventLimits {
    /// Recent events kept per session for `events` and for new watchers.
    public static let retained = 500
    /// Events buffered per watcher before the oldest are dropped.
    public static let subscriberBuffer = 256
}
