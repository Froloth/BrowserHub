/// Checks filesystem paths that come from outside (output files, `--save-as` targets, upload files).
///
/// Pure and lexical: the path must be absolute, contain no NUL byte and no `..` component, and, when the
/// sandbox has a root, lie inside that root. `.` components and repeated slashes are removed. Symbolic links
/// are not resolved here; the boundary that opens the file decides what it follows.
public struct PathSandbox: Sendable, Equatable {
    /// The directory every path must lie inside, or nil for any absolute path.
    public let root: String?

    public init(root: String? = nil) {
        self.root = root.map(Self.normalized)
    }

    /// Returns the normalized path, or throws `invalid_arguments` (malformed) or `policy_blocked` (escapes).
    @discardableResult
    public func validate(_ path: String, purpose: String) throws(ABError) -> String {
        guard !path.isEmpty else {
            throw ABError(.invalidArguments, "the \(purpose) path is empty")
        }
        guard !path.utf8.contains(0) else {
            throw ABError(.invalidArguments, "the \(purpose) path contains a NUL byte")
        }
        guard path.hasPrefix("/") else {
            throw ABError(
                .invalidArguments, "the \(purpose) path must be absolute",
                details: ["path": .string(String(path.prefix(256)))])
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains("..") else {
            throw ABError(
                .policyBlocked, "the \(purpose) path must not contain ..",
                hint: "give the path without parent-directory steps",
                details: ["path": .string(String(path.prefix(256)))])
        }
        let normalizedPath = Self.normalized(path)
        if let root, normalizedPath != root, !normalizedPath.hasPrefix(root == "/" ? "/" : root + "/") {
            throw ABError(
                .policyBlocked, "the \(purpose) path is outside \(root)",
                details: ["path": .string(String(normalizedPath.prefix(256))), "root": .string(root)])
        }
        return normalizedPath
    }

    /// Joins a relative path to `directory`; an absolute path is returned unchanged.
    public static func absolute(_ path: String, relativeTo directory: String) -> String {
        guard !path.hasPrefix("/") else { return path }
        return directory.hasSuffix("/") ? directory + path : directory + "/" + path
    }

    static func normalized(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        return "/" + parts.joined(separator: "/")
    }
}
