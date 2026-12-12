public import ABCore

/// The tabs `BrowserTabs.restore` ended with.
public struct TabRestoreOutcome: Sendable, Equatable {
    public var tabs: [TabInfo]
    /// URLs that did not load or that ended on a page the policy blocks; their tabs show `about:blank`.
    public var failed: [String]
}

extension BrowserTabs {
    /// Opens the URLs of `plan` in tab order, the first in the current tab and the rest in new tabs, then
    /// activates the planned tab. A URL that fails keeps its tab, blank, so positions stay as they were.
    public func restore(
        _ plan: RestorePlan,
        policy: PolicyEngine,
        timeout: Duration
    ) async throws(ABError) -> TabRestoreOutcome {
        var order: [TabID] = []
        var failed: [String] = []
        for (index, url) in plan.urls.enumerated() {
            let page: BrowserPage
            if index == 0 {
                page = try await self.page(for: nil)
            } else {
                page = try await self.page(for: try await newTab(url: nil, timeout: timeout).tab.id)
            }
            order.append(page.tabID)
            if await !Self.load(url, on: page, policy: policy, timeout: timeout) {
                failed.append(url)
            }
        }
        _ = try await switchTab(order[plan.activeIndex])
        return TabRestoreOutcome(tabs: try await list(), failed: failed)
    }

    private static func load(
        _ url: String, on page: BrowserPage, policy: PolicyEngine, timeout: Duration
    ) async -> Bool {
        guard url != "about:blank" else { return true }
        guard let target = try? PageURL(parsing: url),
            let outcome = try? await page.open(target, timeout: timeout)
        else { return false }
        guard policy.violation(forURL: outcome.url) != nil else { return true }
        if let blank = try? PageURL(parsing: "about:blank") {
            _ = try? await page.open(blank, timeout: .seconds(5))
        }
        return false
    }
}
