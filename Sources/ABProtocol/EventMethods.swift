public import ABCore

/// Params of `events.list`: the retained events of a session after `since`.
public struct EventsListParams: Sendable, Equatable, Codable {
    public var session: SessionID
    /// Return only events with a larger `seq`. Defaults to 0, every retained event.
    public var since: Int?
    /// Keep only the oldest `limit` matching events, from 1 to 500.
    public var limit: Int?
    /// Event kind names; empty or nil keeps every kind.
    public var kinds: [String]?

    public init(session: SessionID, filter: SessionEventFilter = SessionEventFilter(), limit: Int? = nil) {
        self.session = session
        self.since = filter.since == 0 ? nil : Int(filter.since)
        self.limit = limit
        self.kinds = filter.kinds.isEmpty ? nil : filter.kinds.map(\.rawValue).sorted()
    }

    public func filter() throws(ABError) -> SessionEventFilter {
        try SessionEventFilter.validated(since: since, kinds: kinds)
    }
}

public struct EventsListResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var events: [SessionEvent]
    /// The `seq` the next event of the session will get.
    public var nextSeq: UInt64

    public init(session: SessionID, events: [SessionEvent], nextSeq: UInt64) {
        self.session = session
        self.events = events
        self.nextSeq = nextSeq
    }
}

/// Params of `events.subscribe`. The connection then carries only `EventStreamFrame` lines.
public struct EventsSubscribeParams: Sendable, Equatable, Codable {
    public var session: SessionID
    /// Replay retained events after this `seq` first. Without it only new events are sent.
    public var since: Int?
    public var kinds: [String]?
    /// End the stream after this many events.
    public var maxEvents: Int?
    /// End the stream after this many milliseconds.
    public var timeoutMs: Int?

    public init(session: SessionID, filter: SessionEventFilter? = nil, maxEvents: Int? = nil, timeoutMs: Int? = nil) {
        self.session = session
        self.since = filter.map { Int($0.since) }
        self.kinds = filter.flatMap { $0.kinds.isEmpty ? nil : $0.kinds.map(\.rawValue).sorted() }
        self.maxEvents = maxEvents
        self.timeoutMs = timeoutMs
    }

    public func filter() throws(ABError) -> SessionEventFilter {
        try SessionEventFilter.validated(since: since, kinds: kinds)
    }
}

/// The reply to `events.subscribe`, sent before the first event.
public struct EventsSubscribeResult: Sendable, Equatable, Codable {
    public var session: SessionID
    /// The `seq` the next new event will get; replayed events have smaller numbers.
    public var nextSeq: UInt64

    public init(session: SessionID, nextSeq: UInt64) {
        self.session = session
        self.nextSeq = nextSeq
    }
}

/// Why an event stream ended.
public enum EventStreamEndReason: String, Sendable, Codable {
    case maxEvents
    case timeout
    /// The session's event log was closed (the daemon is stopping).
    case closed
}

/// The last line of an event stream.
public struct EventStreamEnd: Sendable, Equatable, Codable {
    public var reason: EventStreamEndReason
    public var delivered: Int
    /// Events this watcher lost because it read too slowly.
    public var dropped: Int

    public init(reason: EventStreamEndReason, delivered: Int, dropped: Int) {
        self.reason = reason
        self.delivered = delivered
        self.dropped = dropped
    }
}

/// One line of an event stream after the `events.subscribe` reply: an event, or the end of the stream.
public struct EventStreamFrame: Sendable, Equatable, Codable {
    public var event: SessionEvent?
    public var end: EventStreamEnd?

    public init(event: SessionEvent) {
        self.event = event
    }

    public init(end: EventStreamEnd) {
        self.end = end
    }
}

extension SessionEventFilter {
    static func validated(since: Int?, kinds: [String]?) throws(ABError) -> Self {
        guard (since ?? 0) >= 0 else {
            throw ABError(.invalidArguments, "since must be 0 or more")
        }
        return Self(
            since: UInt64(since ?? 0),
            kinds: try SessionEventKind.parseList((kinds ?? []).joined(separator: ",")))
    }
}

extension RPCCodec {
    /// Decodes one line of an event stream.
    public static func decodeEventFrame(_ frame: [UInt8]) throws(ABError) -> EventStreamFrame {
        do {
            return try JSONCoding.decode(EventStreamFrame.self, from: frame)
        } catch {
            throw ABError(.daemonUnreachable, "malformed event frame from daemon")
        }
    }
}
