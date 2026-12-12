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

/// Helpers for raw file descriptors.
public enum Descriptor {
    /// Creates a pipe. Both ends are close-on-exec so they are not inherited by accident.
    public static func makePipe() throws(SystemError) -> (readEnd: CInt, writeEnd: CInt) {
        var fds: [CInt] = [-1, -1]
        guard pipe(&fds) == 0 else { throw .last("pipe") }
        for fd in fds {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
                let error = SystemError.last("fcntl(F_SETFD)")
                closeQuietly(fds[0])
                closeQuietly(fds[1])
                throw error
            }
            #if canImport(Darwin)
            _ = fcntl(fd, F_SETNOSIGPIPE, 1)
            #endif
        }
        return (fds[0], fds[1])
    }

    public static func closeQuietly(_ fd: CInt) {
        _ = close(fd)
    }

    /// Reads all bytes from `fd` until EOF, retrying across interrupts.
    public static func readToEnd(_ fd: CInt) -> [UInt8] {
        var result: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = chunk.withUnsafeMutableBytes { buffer in
                read(fd, buffer.baseAddress, buffer.count)
            }
            if count > 0 {
                result.append(contentsOf: chunk[..<count])
            } else if count == -1, errno == EINTR {
                continue
            } else {
                return result
            }
        }
    }

    /// Writes `bytes` to `fd`, retrying across interrupts and stopping cleanly on closed pipes.
    public static func writeAllQuietly(_ fd: CInt, _ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return write(fd, base.advanced(by: offset), bytes.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written == -1, errno == EINTR {
                continue
            } else {
                return
            }
        }
    }
}

/// An exclusive advisory lock on a file. The lock is released when the object is deallocated
/// or when the process exits, whichever comes first.
public final class FileLock: Sendable {
    private let fd: CInt

    private init(fd: CInt) {
        self.fd = fd
    }

    deinit {
        Descriptor.closeQuietly(fd)
    }

    /// Tries to take the lock without blocking. Returns nil when another process holds it.
    public static func tryAcquire(path: String) throws(SystemError) -> FileLock? {
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .last("open(\(path))") }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
            return FileLock(fd: descriptor)
        }
        let code = errno
        Descriptor.closeQuietly(descriptor)
        if code == EWOULDBLOCK { return nil }
        throw SystemError(function: "flock", code: code)
    }
}

public enum PrivateDirectory {
    /// Creates `path` (and parents) and forces its mode to `0700`.
    public static func ensure(_ path: String) throws {
        try FileManager.default.createDirectory(
            atPath: path,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard chmod(path, 0o700) == 0 else { throw SystemError.last("chmod(\(path))") }
    }
}

public enum CurrentProcess {
    public static var pid: Int32 { getpid() }

    public static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// Absolute path of the running executable with symlinks resolved.
    public static func executablePath() -> String? {
        Bundle.main.executableURL?.resolvingSymlinksInPath().path
    }

    public static var userHomeDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser.path
    }

    public static var temporaryDirectory: String {
        FileManager.default.temporaryDirectory.path
    }
}
