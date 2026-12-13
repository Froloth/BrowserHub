internal import Darwin
internal import Foundation

enum RemoteFileError: Error, Equatable, CustomStringConvertible {
    case symlink(String)
    case notRegularFile(String)
    case wrongOwner(String)
    case system(function: String, path: String, code: Int32)
    case malformed(String)

    var description: String {
        switch self {
        case .symlink(let path): "\(path) is a symbolic link; refusing to follow it"
        case .notRegularFile(let path): "\(path) is not a regular file"
        case .wrongOwner(let path): "\(path) belongs to another user"
        case let .system(function, path, code): "\(function)(\(path)) failed: \(String(cString: strerror(code)))"
        case .malformed(let path): "\(path) is not valid JSON for this version"
        }
    }
}

/// Owner-only files: read without following a symbolic link, written atomically with mode `0600`.
enum RemotePrivateFile {
    /// The contents, or nil when the file does not exist.
    static func read(_ path: String) throws(RemoteFileError) -> Data? {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw .system(function: "lstat", path: path, code: code)
        }
        guard info.st_mode & S_IFMT != S_IFLNK else { throw .symlink(path) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .notRegularFile(path) }
        guard info.st_uid == getuid() else { throw .wrongOwner(path) }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw .system(function: "open", path: path, code: errno) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            return try handle.readToEnd() ?? Data()
        } catch {
            throw .system(function: "read", path: path, code: EIO)
        }
    }

    /// Writes a sibling temporary file with mode `0600`, then renames it over `path`. A symbolic link at `path`
    /// is refused instead of replaced.
    static func write(_ data: Data, to path: String) throws(RemoteFileError) {
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { throw .symlink(path) }
        let temporary = path + ".tmp-" + UUID().uuidString
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .system(function: "open", path: temporary, code: errno) }
        let written = data.withUnsafeBytes { writeAll(descriptor, $0) }
        let synced = written && fsync(descriptor) == 0
        close(descriptor)
        guard synced, rename(temporary, path) == 0 else {
            let code = errno
            unlink(temporary)
            throw .system(function: "write", path: path, code: code)
        }
    }

    /// Removes the file. A missing file is not an error.
    static func remove(_ path: String) {
        unlink(path)
    }

    private static func writeAll(_ descriptor: Int32, _ buffer: UnsafeRawBufferPointer) -> Bool {
        var offset = 0
        while offset < buffer.count {
            guard let base = buffer.baseAddress else { return false }
            let count = Darwin.write(descriptor, base + offset, buffer.count - offset)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return false }
            offset += count
        }
        return true
    }
}
