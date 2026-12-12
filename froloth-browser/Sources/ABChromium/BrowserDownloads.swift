public import ABCDP
public import ABCore
internal import Foundation

/// Tracks the downloads of one browser: `Browser.setDownloadBehavior` sends every download into the
/// session's downloads directory, and `Browser.downloadWillBegin` / `Browser.downloadProgress` update the
/// records. Records are kept in start order with the frame that started them.
public actor BrowserDownloads {
    struct Entry {
        var record: DownloadRecord
        var frameID: String
        /// True once `wait --download` returned it.
        var delivered = false
    }

    let connection: CDPConnection
    let clock = ContinuousClock()
    private var directory: String?
    private var entries: [Entry] = []
    private var eventTask: Task<Void, Never>?
    private var nextWaiterID = 0
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]

    public init(connection: CDPConnection) {
        self.connection = connection
    }

    /// Starts tracking and sends every download into `directory`, which must exist.
    public func enable(directory: String) async throws(ABError) {
        self.directory = directory
        if eventTask == nil {
            let stream = await connection.events()
            eventTask = Task { [weak self] in
                for await event in stream {
                    await self?.handle(event)
                }
            }
        }
        do {
            _ = try await withDeadline(.seconds(10), clock: clock, what: "download setup") { [connection] in
                try await connection.send(
                    "Browser.setDownloadBehavior",
                    params: ["behavior": "allow", "downloadPath": .string(directory), "eventsEnabled": true])
            }
        } catch {
            throw ABError(.engineError, "cannot enable downloads: \(error)")
        }
    }

    /// Whether downloads are tracked: false for a browser froloth-browser connected to and did not start.
    var isEnabled: Bool {
        directory != nil
    }

    public func stop() {
        eventTask?.cancel()
        eventTask = nil
        wakeWaiters()
    }

    func snapshot() -> [Entry] {
        entries
    }

    func markDelivered(_ id: String) {
        if let index = entries.firstIndex(where: { $0.record.id == id }) {
            entries[index].delivered = true
        }
    }

    /// Moves a finished download to `destination` and records the new path.
    func relocate(_ id: String, to destination: String) throws(ABError) -> DownloadRecord {
        guard let index = entries.firstIndex(where: { $0.record.id == id }),
            let source = entries[index].record.path
        else {
            throw ABError(.internalError, "download \(id) has no file to move")
        }
        let manager = FileManager.default
        do {
            let parent = URL(fileURLWithPath: destination).deletingLastPathComponent().path
            try manager.createDirectory(
                atPath: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if manager.fileExists(atPath: destination) {
                try manager.removeItem(atPath: destination)
            }
            try manager.moveItem(atPath: source, toPath: destination)
        } catch {
            throw ABError(.actionFailed, "cannot move the download to \(destination): \(error.localizedDescription)")
        }
        entries[index].record.path = destination
        return entries[index].record
    }

    /// Suspends until a download event arrives or `deadline` passes.
    func waitForChange(until deadline: ContinuousClock.Instant) async {
        let remaining = clock.now.duration(to: deadline)
        guard remaining > .zero, eventTask != nil else { return }
        nextWaiterID += 1
        let id = nextWaiterID
        let timer = Task { [weak self, clock] in
            try? await clock.sleep(for: remaining)
            await self?.resumeWaiter(id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.resumeWaiter(id) }
        }
        timer.cancel()
    }

    private func resumeWaiter(_ id: Int) {
        waiters.removeValue(forKey: id)?.resume()
    }

    private func wakeWaiters() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending.values {
            waiter.resume()
        }
    }

    private func handle(_ event: CDPEvent) {
        guard event.sessionId == nil else { return }
        switch event.method {
        case "Browser.downloadWillBegin":
            guard let id = event.params["guid"]?.stringValue else { return }
            let record = DownloadRecord(
                id: id,
                url: event.params["url"]?.stringValue ?? "",
                suggestedFilename: event.params["suggestedFilename"]?.stringValue ?? "download")
            entries.append(Entry(record: record, frameID: event.params["frameId"]?.stringValue ?? ""))
        case "Browser.downloadProgress":
            handleProgress(event.params)
        default:
            return
        }
        wakeWaiters()
    }

    private func handleProgress(_ params: JSONValue) {
        guard let id = params["guid"]?.stringValue,
            let index = entries.firstIndex(where: { $0.record.id == id })
        else { return }
        var record = entries[index].record
        record.receivedBytes = params["receivedBytes"]?.intValue ?? record.receivedBytes
        if let total = params["totalBytes"]?.intValue, total > 0 {
            record.totalBytes = total
        }
        switch params["state"]?.stringValue {
        case "completed":
            record.state = .completed
            let fallback = directory.map { $0 + "/" + DownloadRecord.safeFilename(record.suggestedFilename) }
            record.path = params["filePath"]?.stringValue ?? fallback
        case "canceled":
            record.state = .canceled
        default:
            record.state = .inProgress
        }
        entries[index].record = record
    }
}
