public import ABCore
public import ABProtocol
internal import NIOCore

extension DaemonConnection {
    /// Subscribes to a session's events and calls `onEvent` for each one until the daemon ends the stream.
    ///
    /// The connection carries nothing else afterwards. When the daemon closes the connection without an end
    /// line, the stream ends with reason `closed`.
    public func streamEvents(
        _ params: EventsSubscribeParams,
        onEvent: (SessionEvent) async throws(ABError) -> Void
    ) async throws(ABError) -> EventStreamEnd {
        nextID += 1
        let encoded: JSONValue
        do {
            encoded = try JSONValue(encoding: params)
        } catch {
            throw ABError(.internalError, "cannot encode request params")
        }
        _ = try await Self.roundTrip(
            RPCRequest(id: nextID, method: RPCMethod.eventsSubscribe.rawValue, params: encoded),
            inbound: &inbound, outbound: outbound)
        var delivered = 0
        while true {
            let frame: [UInt8]?
            do {
                frame = try await inbound.next()
            } catch {
                throw ABError(.daemonUnreachable, "lost the connection to the daemon", retryable: true)
            }
            guard let frame else {
                return EventStreamEnd(reason: .closed, delivered: delivered, dropped: 0)
            }
            let decoded = try RPCCodec.decodeEventFrame(frame)
            if let end = decoded.end {
                return end
            }
            if let event = decoded.event {
                delivered += 1
                try await onEvent(event)
            }
        }
    }
}
