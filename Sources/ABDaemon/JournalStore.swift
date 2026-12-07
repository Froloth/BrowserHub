internal import ABCore
internal import Foundation

/// Reads and writes `sessions/<id>/state.json`, the journal `session resume` reopens a session from.
///
/// The life of the file:
/// - While a session runs, the daemon rewrites it, whole and atomically, with mode 0600: when the session
///   opens or relaunches, and after every command that opens, closes, switches, or navigates a tab.
/// - When a session closes (`session close`, the idle timeout, `daemon stop`), its directory is removed. A
///   session with a named profile keeps `state.json` in it, so `session resume` can bring it back later; a
///   session with a temporary profile loses everything, as its profile is gone too.
/// - When a daemon starts, the janitor kills the browser a dead daemon left behind, then removes the
///   directory, again keeping a `state.json` that decodes and names a profile. A directory that holds only
///   `state.json` is not a crashed session.
enum JournalStore {
    static func write(_ journal: SessionJournal, paths: AppPaths) throws(ABError) {
        let path = SessionJournal.path(in: paths, session: journal.session)
        let temporary = path + ".tmp-" + UUID().uuidString
        let manager = FileManager.default
        guard manager.createFile(
            atPath: temporary, contents: Data(try journal.encoded()), attributes: [.posixPermissions: 0o600])
        else {
            throw ABError(.internalError, "cannot write the session journal of \(journal.session)")
        }
        do {
            let destination = URL(fileURLWithPath: path)
            if manager.fileExists(atPath: path) {
                _ = try manager.replaceItemAt(destination, withItemAt: URL(fileURLWithPath: temporary))
            } else {
                try manager.moveItem(atPath: temporary, toPath: path)
            }
        } catch {
            try? manager.removeItem(atPath: temporary)
            throw ABError(.internalError, "cannot replace the session journal of \(journal.session): \(error)")
        }
    }

    /// The journal of `session`; nil when there is none or it cannot be read.
    static func read(_ session: SessionID, paths: AppPaths) -> SessionJournal? {
        read(atPath: SessionJournal.path(in: paths, session: session), session: session)
    }

    static func read(atPath path: String, session: SessionID) -> SessionJournal? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? SessionJournal.decode(Array(data), expecting: session)
    }

    /// Removes a session directory. With `keepingJournal` its `state.json` stays, and the directory with it.
    static func clearSessionDirectory(_ directory: String, keepingJournal: Bool) {
        let manager = FileManager.default
        guard keepingJournal, manager.fileExists(atPath: directory + "/" + SessionJournal.fileName) else {
            try? manager.removeItem(atPath: directory)
            return
        }
        for name in (try? manager.contentsOfDirectory(atPath: directory)) ?? [] where name != SessionJournal.fileName {
            try? manager.removeItem(atPath: directory + "/" + name)
        }
    }
}
