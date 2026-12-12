internal import ABCore
internal import ABProtocol
internal import NIOCore

/// A watcher that `events.subscribe` started, waiting for its connection to take it over.
struct EventStreamPlan: Sendable {
    var hub: SessionEventHub
    var subscription: SessionEventHub.Subscription
    var maxEvents: Int?
    var timeout: Duration?
}

/// Writes the events of a subscription as `EventStreamFrame` lines until `maxEvents` or the timeout is
/// reached, the event log closes, or the client goes away. The last line names the reason; a client that
/// went away gets nothing more.
enum EventStreamer {
    static func run(_ plan: EventStreamPlan, outbound: NIOAsyncChannelOutboundWriter<[UInt8]>) async {
        let progress = EventStreamProgress()
        let reason = await withTaskGroup(of: EventStreamEndReason?.self) { group in
            group.addTask {
                await deliver(plan, progress: progress, outbound: outbound)
            }
            if let timeout = plan.timeout {
                group.addTask {
                    (try? await Task.sleep(for: timeout)) == nil ? nil : .timeout
                }
            }
            let first: EventStreamEndReason? = await group.next().flatMap(\.self)
            group.cancelAll()
            return first
        }
        let id = plan.subscription.id
        await plan.hub.unsubscribe(id)
        guard let reason else { return }
        let end = EventStreamEnd(
            reason: reason, delivered: progress.delivered, dropped: await plan.hub.droppedCount(of: id))
        _ = try? await outbound.write(try RPCCodec.encode(EventStreamFrame(end: end)))
    }

    /// Returns `.maxEvents` or `.closed`, or nil when the task was cancelled or a write failed.
    private static func deliver(
        _ plan: EventStreamPlan,
        progress: EventStreamProgress,
        outbound: NIOAsyncChannelOutboundWriter<[UInt8]>
    ) async -> EventStreamEndReason? {
        for await event in plan.subscription.events {
            do {
                try await outbound.write(try RPCCodec.encode(EventStreamFrame(event: event)))
            } catch {
                return nil
            }
            let delivered = progress.increment()
            if let maxEvents = plan.maxEvents, delivered >= maxEvents {
                return .maxEvents
            }
        }
        return Task.isCancelled ? nil : .closed
    }
}
