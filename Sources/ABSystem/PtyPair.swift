#if canImport(Darwin)
internal import Darwin
#elseif canImport(Glibc)
internal import Glibc
#elseif canImport(Musl)
internal import Musl
#else
#error("unsupported platform")
#endif

/// A pseudo-terminal: `terminal` is what a program uses as its tty and `primary` is the side a terminal
/// emulator holds. Tests use it to run a `TerminalDevice` against a real tty without a screen.
public final class PtyPair: Sendable {
    /// The emulator side. Bytes written here arrive at `terminal` as keyboard input.
    public let primary: CInt
    /// The tty side.
    public let terminal: CInt
    public let terminalPath: String

    /// Opens a new pseudo-terminal of the given size.
    public init(cols: Int = 80, rows: Int = 24) throws(SystemError) {
        let opened = posix_openpt(O_RDWR | O_NOCTTY)
        guard opened >= 0 else { throw .last("posix_openpt") }
        do throws(SystemError) {
            guard grantpt(opened) == 0 else { throw SystemError.last("grantpt") }
            guard unlockpt(opened) == 0 else { throw SystemError.last("unlockpt") }
            var name = [CChar](repeating: 0, count: 1024)
            guard ptsname_r(opened, &name, name.count) == 0 else { throw SystemError.last("ptsname_r") }
            let bytes = name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let path = String(validating: bytes, as: UTF8.self) ?? ""
            let tty = open(path, O_RDWR | O_NOCTTY)
            guard tty >= 0 else { throw SystemError.last("open(\(path))") }
            _ = fcntl(opened, F_SETFD, FD_CLOEXEC)
            _ = fcntl(tty, F_SETFD, FD_CLOEXEC)
            primary = opened
            terminal = tty
            terminalPath = path
        } catch {
            Descriptor.closeQuietly(opened)
            throw error
        }
        try resize(cols: cols, rows: rows, notify: false)
    }

    deinit {
        Descriptor.closeQuietly(terminal)
        Descriptor.closeQuietly(primary)
    }

    /// Sets the size of the terminal.
    ///
    /// The kernel signals a size change to the foreground process group of the terminal. A process that
    /// only holds the descriptors is not in it, so with `notify` this process is sent the signal the
    /// same way, and a `TerminalDevice` on `terminal` reports the new size.
    public func resize(cols: Int, rows: Int, notify: Bool = true) throws(SystemError) {
        var window = winsize()
        window.ws_col = UInt16(clamping: cols)
        window.ws_row = UInt16(clamping: rows)
        guard ioctl(primary, UInt(TIOCSWINSZ), &window) == 0 else { throw .last("ioctl(TIOCSWINSZ)") }
        if notify { _ = kill(getpid(), SIGWINCH) }
    }

    /// Types `bytes` into the terminal.
    public func send(_ bytes: [UInt8]) throws(SystemError) {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withContiguousStorageIfAvailable { rest in
                write(primary, rest.baseAddress, rest.count)
            } ?? -1
            if count < 0 {
                if errno == EINTR { continue }
                throw .last("write")
            }
            sent += count
        }
    }

    /// Reads what was written to the terminal. Waits up to `milliseconds` for the first byte and
    /// returns an empty array when none came.
    public func receive(
        waitingMilliseconds milliseconds: Int32, limit: Int = 65_536
    ) throws(SystemError) -> [UInt8] {
        var descriptor = pollfd(fd: primary, events: Int16(POLLIN), revents: 0)
        let ready = poll(&descriptor, 1, milliseconds)
        if ready < 0, errno != EINTR { throw .last("poll") }
        guard ready > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: limit)
        let count = read(primary, &buffer, buffer.count)
        // A closed terminal side reads as an error on some systems and as end of file on others.
        return count > 0 ? Array(buffer[..<count]) : []
    }
}
