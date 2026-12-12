internal import ABChromium
internal import ABCore
internal import ABProtocol
internal import Foundation

/// Keeps `state.json` up to date while a session runs; see `JournalStore` for the life of the file.
extension SessionManager {
    /// Rewrites the journal of a running session with `tabs`. A failed write does not fail the command
    /// that caused it.
    func writeJournal(_ id: SessionID, tabs: [TabInfo]) {
        guard let entry = sessions[id], entry.browser.process != nil else { return }
        var journal = SessionJournal(
            session: id, headless: entry.info.browser.headless, profile: entry.info.profile,
            policy: entry.policy.config,
            tabs: tabs.map { JournalTabEntry(id: $0.id, url: $0.url, title: $0.title) })
        journal.activeTab = tabs.first(where: \.active)?.id
        journal.updatedAtEpochSeconds = Int64(Date().timeIntervalSince1970)
        try? JournalStore.write(journal, paths: paths)
    }

    /// Records the tabs of a session in its journal, in the session's command queue so that the journal
    /// follows the order of the commands. A session whose tabs cannot be listed keeps its last journal.
    func recordTabs(of id: SessionID) async {
        guard sessions[id]?.info.state == .running else { return }
        _ = try? await withPage(of: id, timeout: .seconds(5)) { browser, _ async throws(ABError) in
            let tabs = try await browser.tabs.list()
            await self.writeJournal(id, tabs: tabs)
        }
    }

    /// The journal `session resume` reopens a stopped session from.
    func journal(of id: SessionID) throws(ABError) -> SessionJournal {
        guard let journal = JournalStore.read(id, paths: paths) else {
            throw ABError(
                .sessionNotFound, "no running session and no journal named \(id)",
                hint: "only a session opened with --profile can be resumed after it closes",
                details: ["session": .string(id.rawValue)])
        }
        return journal
    }
}
