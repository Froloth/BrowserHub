internal import Foundation

/// Identifies one build of an executable by its size and modification time.
///
/// A client compares the identity of the daemon binary on disk with the one the running
/// daemon reports, so a daemon left over from an older build is replaced instead of reused.
public enum BuildIdentity {
    public static let version = "0.1.0-dev"

    public static func ofExecutable(atPath path: String) -> String {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
            let size = attributes[.size] as? UInt64,
            let modified = attributes[.modificationDate] as? Date
        else {
            return version
        }
        return "\(version)+\(size).\(Int64(modified.timeIntervalSince1970 * 1000))"
    }
}
