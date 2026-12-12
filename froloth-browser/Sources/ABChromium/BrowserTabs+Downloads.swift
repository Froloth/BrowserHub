public import ABCore

/// Downloads, attributed to the tab whose frame started them.
extension BrowserTabs {
    /// Sends every download of the browser into `directory` and starts tracking them.
    public func enableDownloads(into directory: String) async throws(ABError) {
        try await downloads.enable(directory: directory)
    }

    /// Every download in start order, or only those of `tab`.
    public func downloadList(tab: TabID?) async throws(ABError) -> [DownloadRecord] {
        try await ensureInitialized()
        try await requireDownloadTracking()
        var result: [DownloadRecord] = []
        for entry in await downloads.snapshot() {
            var record = entry.record
            record.tab = await owner(ofFrame: entry.frameID)
            if tab == nil || record.tab == tab {
                result.append(record)
            }
        }
        return result
    }

    /// Returns the oldest download of `tab` (or of any tab) that no earlier wait returned, once it finished.
    /// A canceled download fails with `action_failed`; `saveAs` moves the finished file there.
    public func waitForDownload(
        tab: TabID?,
        timeout: Duration,
        saveAs: String?
    ) async throws(ABError) -> DownloadRecord {
        try await ensureInitialized()
        try await requireDownloadTracking()
        let deadline = clock.now + timeout
        while true {
            if let finished = await nextFinishedDownload(tab: tab) {
                await downloads.markDelivered(finished.id)
                guard finished.state == .completed else {
                    throw ABError(
                        .actionFailed, "the download of \(finished.suggestedFilename) was canceled",
                        details: ["url": .string(String(finished.url.prefix(256)))])
                }
                guard let saveAs else { return finished }
                var moved = try await downloads.relocate(finished.id, to: saveAs)
                moved.tab = finished.tab
                return moved
            }
            guard clock.now < deadline else {
                throw ABError(
                    .timeout, "no download finished within \(timeout)",
                    hint: "start the download first, for example with `froloth-browser click`", retryable: true)
            }
            await downloads.waitForChange(until: deadline)
        }
    }

    /// The first undelivered download of the tab when it is no longer in progress. Nil while it still runs
    /// or when there is none.
    private func nextFinishedDownload(tab: TabID?) async -> DownloadRecord? {
        for entry in await downloads.snapshot() where !entry.delivered {
            var record = entry.record
            record.tab = await owner(ofFrame: entry.frameID)
            guard tab == nil || record.tab == tab else { continue }
            return record.state == .inProgress ? nil : record
        }
        return nil
    }

    /// The tab one of whose frames is `frameID`.
    private func owner(ofFrame frameID: String) async -> TabID? {
        guard !frameID.isEmpty else { return nil }
        for id in entries.keys.sorted() {
            if let page = entries[id]?.page, await page.ownsFrame(frameID) {
                return id
            }
        }
        return nil
    }

    private func requireDownloadTracking() async throws(ABError) {
        guard await downloads.isEnabled else {
            throw ABError(
                .actionFailed, "downloads are not tracked in a session connected to a running browser",
                hint: "a connected browser keeps its own download settings; "
                    + "use a session froloth-browser starts to wait for downloads")
        }
    }
}
