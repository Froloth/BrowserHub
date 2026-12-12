import Foundation

/// What a failing end-to-end test leaves behind: the daemon log of its home, which `cleanUp` deletes, and
/// reports written to stderr and to files, which reach the log even when an issue message does not.
extension CLI {
    /// The last `lines` lines of this home's daemon log, or a note when there is none.
    func daemonLogTail(lines: Int) -> String {
        guard let log = try? String(contentsOfFile: home + "/logs/daemon.log", encoding: .utf8) else {
            return "(no daemon log)"
        }
        return log.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    /// Writes a line to stderr at once, so that it reaches the test log even when an issue message does not.
    static func note(_ line: String) {
        FileHandle.standardError.write(Data(("[e2e] " + line + "\n").utf8))
    }

    /// Writes a failure report under `$TMPDIR/froloth-e2e-diagnostics/` and returns its path.
    static func writeDiagnostics(_ text: String, named name: String) -> String? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("froloth-e2e-diagnostics")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(8)).txt")
        guard (try? Data(text.utf8).write(to: file)) != nil else { return nil }
        return file.path
    }
}
