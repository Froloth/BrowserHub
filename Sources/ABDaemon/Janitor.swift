internal import ABCore
internal import ABSystem
internal import Foundation

/// What the daemon writes down about a browser it started, so that a later daemon can find the browser
/// if this one dies without closing it.
struct BrowserRecord: Codable, Equatable {
    static let fileName = "browser.json"

    var pid: Int32
    /// Tells this browser from another process that later got the same pid.
    var startToken: UInt64
    var userDataDirectory: String

    func write(toSessionDirectory directory: String) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: URL(fileURLWithPath: directory + "/" + Self.fileName), options: .atomic)
    }

    static func read(fromSessionDirectory directory: String) -> Self? {
        guard let data = FileManager.default.contents(atPath: directory + "/" + fileName) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

/// Removes what a daemon that died left behind.
///
/// A browser normally exits when its pipe to the daemon closes, but that can take many seconds, and a
/// browser that hangs never does. Sessions do not outlive their daemon, so at daemon start every
/// session directory is a leftover: its browser is killed if it still runs, then the directory goes. Only
/// a journal (`state.json`) that names a profile stays, for `session resume`; see `JournalStore`.
enum Janitor {
    static func sweep(paths: AppPaths, gracePeriod: Duration = .seconds(5), log: (String) -> Void) async {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: paths.sessionsDirectory)) ?? []
        for name in names.sorted() {
            let directory = paths.sessionsDirectory + "/" + name
            if let record = BrowserRecord.read(fromSessionDirectory: directory),
                ProcessTable.killGroup(leader: record.pid, startToken: record.startToken) {
                let isGone = await waitUntilGone(record, within: gracePeriod)
                let suffix = isGone ? "" : "; it is still there"
                log("killed the leftover browser of session \(name), pid \(record.pid)\(suffix)")
            }
            let journal = (try? SessionID(name)).flatMap { session in
                JournalStore.read(atPath: directory + "/" + SessionJournal.fileName, session: session)
            }
            JournalStore.clearSessionDirectory(directory, keepingJournal: journal?.profile != nil)
        }
    }

    private static func waitUntilGone(_ record: BrowserRecord, within limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while ProcessTable.startToken(of: record.pid) == record.startToken {
            guard clock.now < deadline else { return false }
            try? await clock.sleep(for: .milliseconds(20))
        }
        return true
    }
}
