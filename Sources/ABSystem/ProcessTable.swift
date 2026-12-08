#if canImport(Darwin)
internal import Darwin
#elseif canImport(Glibc)
internal import Glibc
#elseif canImport(Musl)
internal import Musl
#else
#error("unsupported platform")
#endif
internal import Foundation

/// Looks at processes that are not children of this process.
public enum ProcessTable {
    /// A value that differs between two processes that had the same pid at different times.
    /// Nil when no process has this pid, or when the process belongs to another user.
    ///
    /// The value is only compared for equality. On Darwin it is the start time in microseconds; on
    /// Linux it is the start time in clock ticks since boot.
    public static func startToken(of pid: Int32) -> UInt64? {
        guard pid > 1 else { return nil }
        #if canImport(Darwin)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        #else
        // Field 22 of /proc/<pid>/stat. The command name in field 2 may contain spaces and
        // parentheses, so fields are counted from the last closing parenthesis.
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
            let end = stat.lastIndex(of: ")")
        else { return nil }
        let fields = stat[stat.index(after: end)...].split(separator: " ")
        return fields.count > 19 ? UInt64(fields[19]) : nil
        #endif
    }

    /// Kills the process group led by `pid` if that process still has the given start token.
    /// Returns false when the process is gone or the pid now belongs to another process.
    @discardableResult
    public static func killGroup(leader pid: Int32, startToken: UInt64) -> Bool {
        guard pid > 1, self.startToken(of: pid) == startToken else { return false }
        _ = kill(-pid, SIGKILL)
        return true
    }

    /// True when `pid` exists and can be signalled by this user.
    public static func isAlive(_ pid: Int32) -> Bool {
        sendSignal(0, to: pid)
    }

    /// Sends `signal` to `pid` (pass `0` to probe existence without delivering a signal).
    @discardableResult
    public static func sendSignal(_ signal: Int32, to pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        return kill(pid, signal) == 0
    }
}
