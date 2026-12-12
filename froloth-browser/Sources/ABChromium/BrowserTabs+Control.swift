internal import ABCore

/// What the control lease needs from the tabs of a browser.
extension BrowserTabs {
    /// Forgets the refs of every open tab. Returns how many tabs there were.
    @discardableResult
    public func clearAllRefs() async -> Int {
        let pages = entries.values.map(\.page)
        for page in pages {
            await page.clearRefs()
        }
        return pages.count
    }

    /// The URL of the active tab, or an empty string when no tab can be read.
    public func activeURL() async -> String {
        guard let page = try? await page(for: nil) else { return "" }
        if let live = await page.liveSummaryIfAttached(), !live.url.isEmpty {
            return live.url
        }
        return await page.lastKnownURL()
    }
}
