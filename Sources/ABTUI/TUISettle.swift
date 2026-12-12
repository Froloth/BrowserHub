import ABCore

/// Reads a snapshot again while it comes back blank because its document is still on its way: a form
/// submit, a redirect or a script navigation read between the commit of the new document and its first
/// content. The re-reads are bounded, so a page that really is empty ends the round all the same.
public enum TUISettle {
    /// The waits before each re-read. Three re-reads at most, 1.75 seconds in all.
    public static let delays: [Duration] = [.milliseconds(250), .milliseconds(500), .milliseconds(1000)]

    /// True when `reading` holds a snapshot with no content of a page that is not an `about:` page.
    public static func isUnsettled(_ reading: TUIReading) -> Bool {
        guard reading.failure == nil, let snapshot = reading.snapshot else { return false }
        guard snapshot.nodes.isEmpty, snapshot.markdown?.isEmpty ?? true else { return false }
        let url = snapshot.url.lowercased()
        return !url.isEmpty && !url.hasPrefix("about:")
    }

    /// `first`, with its snapshot read again after each of `delays` for as long as it stays unsettled.
    /// Stops at once when `isCurrent` says newer work is waiting, which reads the page again itself, or
    /// when the task is cancelled. Returns the reading and the number of re-reads made.
    public static func settle(
        _ first: TUIReading,
        delays: [Duration] = Self.delays,
        sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        isCurrent: () -> Bool,
        readAgain: () async -> TUIReading
    ) async -> (reading: TUIReading, attempts: Int) {
        var reading = first
        var attempts = 0
        for delay in delays {
            guard isUnsettled(reading), isCurrent(), !Task.isCancelled else { break }
            await sleep(delay)
            guard isCurrent(), !Task.isCancelled else { break }
            let again = await readAgain()
            attempts += 1
            reading.snapshot = again.snapshot ?? reading.snapshot
            reading.failure = again.failure
        }
        return (reading, attempts)
    }
}
