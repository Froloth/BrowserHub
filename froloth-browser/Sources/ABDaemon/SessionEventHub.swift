internal import ABChromium
internal import ABCore
internal import Foundation
internal import Synchronization

/// The event log of one session: numbers events, keeps the newest 500, and fans them out to watchers.
///
/// Events enter through `post`, which any thread may call; one consumer task stamps them in the order they
/// were posted. Each watcher gets an `AsyncStream` that keeps its newest 256 undelivered events and counts
/// the ones it lost. Nothing runs on a timer: the consumer and the watchers wait on their streams.
actor SessionEventHub {
    /// A watcher's view of the hub.
    struct Subscription: Sendable {
        var id: Int
        var events: AsyncStream<SessionEvent>
        /// The `seq` the next new event will get.
        var nextSeq: UInt64
    }

    private enum Ingress: Sendable {
        case event(SessionEvent)
        /// Resumed once every event posted before it is stamped.
        case barrier(CheckedContinuation<Void, Never>)
    }

    private struct Subscriber {
        var continuation: AsyncStream<SessionEvent>.Continuation
        var filter: SessionEventFilter
        var dropped = 0
    }

    nonisolated let session: SessionID
    nonisolated private let ingress: AsyncStream<Ingress>.Continuation
    private let now: @Sendable () -> Int64
    private var retained = TelemetryRing<SessionEvent>(capacity: SessionEventLimits.retained)
    private var nextSeq: UInt64 = 1
    private var subscribers: [Int: Subscriber] = [:]
    /// Drop counts of watchers that ended, until someone reads them.
    private var endedDropCounts: [Int: Int] = [:]
    private var nextSubscriberID = 0
    private var isClosed = false

    init(session: SessionID, now: @escaping @Sendable () -> Int64 = SessionEventHub.wallClockMs) {
        self.session = session
        self.now = now
        let (stream, continuation) = AsyncStream<Ingress>.makeStream()
        self.ingress = continuation
        Task { [weak self] in
            for await item in stream {
                await self?.ingest(item)
            }
        }
    }

    static func wallClockMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    // MARK: - Posting

    /// Queues an event. Its `seq` and `timestampMs` are assigned when it is taken off the queue.
    nonisolated func post(_ event: SessionEvent) {
        ingress.yield(.event(event))
    }

    /// Queues the event for a tab signal.
    nonisolated func post(_ signal: PageSignal, from tab: TabID) {
        post(Self.event(for: signal, tab: tab, session: session))
    }

    /// Returns once every event posted before the call is numbered and delivered.
    func settle() async {
        await withCheckedContinuation { continuation in
            if case .terminated = ingress.yield(.barrier(continuation)) {
                continuation.resume()
            }
        }
    }

    private func ingest(_ item: Ingress) {
        switch item {
        case .barrier(let continuation):
            continuation.resume()
        case .event(var event):
            guard !isClosed else { return }
            event.seq = nextSeq
            event.timestampMs = now()
            nextSeq += 1
            retained.append(event)
            for (id, subscriber) in subscribers where subscriber.filter.matches(event) {
                deliver(event, to: id, through: subscriber.continuation)
            }
        }
    }

    private func deliver(
        _ event: SessionEvent,
        to id: Int,
        through continuation: AsyncStream<SessionEvent>.Continuation
    ) {
        if case .dropped = continuation.yield(event) {
            subscribers[id]?.dropped += 1
        }
    }

    // MARK: - Reading

    /// The retained events that pass `filter`, oldest first, at most `limit` of them.
    func events(_ filter: SessionEventFilter, limit: Int?) async -> (events: [SessionEvent], nextSeq: UInt64) {
        await settle()
        let matching = retained.elements.filter(filter.matches)
        return (limit.map { Array(matching.prefix($0)) } ?? matching, nextSeq)
    }

    /// Starts a watcher. With `replay` the retained events that pass `filter` come first.
    func subscribe(_ filter: SessionEventFilter, replay: Bool) async -> Subscription {
        await settle()
        let (stream, continuation) = AsyncStream<SessionEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(SessionEventLimits.subscriberBuffer))
        nextSubscriberID += 1
        let id = nextSubscriberID
        guard !isClosed else {
            continuation.finish()
            return Subscription(id: id, events: stream, nextSeq: nextSeq)
        }
        subscribers[id] = Subscriber(continuation: continuation, filter: filter)
        if replay {
            for event in retained.elements where filter.matches(event) {
                deliver(event, to: id, through: continuation)
            }
        }
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return Subscription(id: id, events: stream, nextSeq: nextSeq)
    }

    /// Events the watcher lost because its buffer was full.
    func droppedCount(of id: Int) -> Int {
        subscribers[id]?.dropped ?? endedDropCounts.removeValue(forKey: id) ?? 0
    }

    func unsubscribe(_ id: Int) {
        guard let ended = subscribers.removeValue(forKey: id) else { return }
        if endedDropCounts.count >= SessionEventLimits.retained {
            endedDropCounts.removeAll()
        }
        endedDropCounts[id] = ended.dropped
        ended.continuation.finish()
    }

    var subscriberCount: Int { subscribers.count }

    /// Ends every watcher and ignores later events. Used when the daemon stops.
    func close() {
        isClosed = true
        let ending = subscribers
        subscribers.removeAll()
        for subscriber in ending.values {
            subscriber.continuation.finish()
        }
    }

    // MARK: - Mapping

    static func event(for signal: PageSignal, tab: TabID, session: SessionID) -> SessionEvent {
        switch signal {
        case .console(let entry):
            var event = SessionEvent(.consoleAdded, session: session, tab: tab)
            event.console = entry
            return event
        case .network(let record):
            var event = SessionEvent(.networkRecorded, session: session, tab: tab)
            event.url = record.url
            event.network = record.masked()
            return event
        case .dialogOpened(let dialog):
            var event = SessionEvent(.dialogOpened, session: session, tab: tab)
            event.dialog = dialog
            event.text = dialog.message
            event.url = dialog.url
            return event
        case .dialogClosed:
            return SessionEvent(.dialogClosed, session: session, tab: tab)
        }
    }
}

/// Counts what an event stream delivered, shared between the delivering task and the one that ends it.
final class EventStreamProgress: Sendable {
    private let count = Mutex(0)

    func increment() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }

    var delivered: Int { count.withLock { $0 } }
}
