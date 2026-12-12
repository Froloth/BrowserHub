// The native messaging host of the BrowserHub Chrome extension (`browserctl --native-host`).
// Moved from mac-pilot 6965390 mac-cu-src/Browser.swift `runNativeHost` and `validateChromeSocketPath` (see
// THIRD_PARTY_NOTICES.md). BrowserHub names each socket after the Chrome profile, so one profile's host never
// removes another profile's socket, and it limits message sizes in both directions.
import Darwin
import Foundation

/// Names and limits of the BrowserHub extension and its native messaging host (migration plan Q2).
public enum NativeMessaging {
    public static let hostName = "dev.browserhub.host"
    /// The id Chrome derives from the public key in chrome-extension/manifest.json.
    public static let extensionID = "mkdhchfcbldgnifojkannikdicnnakmd"
    public static var origin: String { "chrome-extension://\(extensionID)/" }
    /// Chrome takes at most 1 MiB in one message from a host.
    public static let maxToChrome = 1 << 20
    /// Chrome sends at most 64 MiB in one message to a host.
    public static let maxFromChrome = 64 << 20

    /// A message for Chrome: its length as 4 bytes in native byte order, then the JSON.
    public static func frame(_ message: Data) throws -> Data {
        guard message.count <= maxToChrome else {
            throw BrowserError(.invalidRequest, "The request is \(message.count) bytes; Chrome takes at most \(maxToChrome) bytes from BrowserHub.")
        }
        var length = UInt32(message.count).littleEndian
        return Data(bytes: &length, count: 4) + message
    }
    /// The length in a 4-byte header from Chrome, refused above `maxFromChrome`.
    public static func length(_ header: Data) throws -> Int {
        guard header.count == 4 else { throw BrowserError(.browser, "A native message header has 4 bytes.") }
        let length = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
        guard length <= maxFromChrome else { throw BrowserError(.browser, "A message from Chrome of \(length) bytes is over the \(maxFromChrome)-byte limit.") }
        return length
    }
    /// Whether Chrome started this process as the host: Chrome passes the extension's origin as the first argument.
    public static func isHostLaunch(_ arguments: [String]) -> Bool {
        arguments.dropFirst().first == "--native-host" || arguments.dropFirst().first?.hasPrefix("chrome-extension://") == true
    }
}

extension BrowserHome {
    /// Sockets of the native hosts, one per Chrome profile with the extension.
    public var chromeSockets: URL { folder.appendingPathComponent("chrome-sockets") }
}

/// A Unix socket path must fit in `sockaddr_un` with room to spare.
public func validateChromeSocketPath(_ url: URL) throws {
    guard url.path.utf8.count < 100 else { throw BrowserError(.refused, "Chrome extension socket path must be under 100 bytes: \(url.path)") }
}

/// The socket of the host for the Chrome profile `profile` (16 lowercase hex digits that the extension chose).
public func profileSocket(_ folder: URL, profile: String) throws -> URL {
    guard profile.count == 16, profile.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
        throw BrowserError(.invalidRequest, "A BrowserHub extension profile id is 16 lowercase hex digits, not \"\(profile)\".")
    }
    let url = folder.appendingPathComponent(profile + ".sock")
    try validateChromeSocketPath(url)
    return url
}

func socketAddress<T>(_ socket: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(socket.path.utf8.prefix($0.count - 1))) }
    return withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        var off = 0
        while off < raw.count {
            let n = write(fd, raw.baseAddress! + off, raw.count - off)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            off += n
        }
        return true
    }
}
func readExactly(_ fd: Int32, _ count: Int) -> Data? {
    var data = Data(count: count), off = 0
    let ok = data.withUnsafeMutableBytes { raw -> Bool in
        while off < count {
            let n = read(fd, raw.baseAddress! + off, count - off)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            off += n
        }
        return true
    }
    return ok ? data : nil
}

/// Reads newline-delimited lines of at most `limit` bytes. A longer line ends the stream.
final class BoundedLineReader {
    let fd: Int32, limit: Int
    private var buf = Data()
    init(_ fd: Int32, limit: Int = .max) { (self.fd, self.limit) = (fd, limit) }
    /// The next line without its newline, or nil at the end or past the limit.
    func nextLine() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let nl = buf.firstIndex(of: 0x0a) {
                let line = Data(buf[buf.startIndex..<nl]); buf.removeSubrange(buf.startIndex...nl)
                return line
            }
            guard buf.count <= limit else { return nil }
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            buf.append(contentsOf: chunk[0..<n])
        }
    }
    func next() -> [String: Any]? { nextLine().map { parseJSONDict($0) ?? [:] } }
}

func executablePath(of pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
}

/// Why `client` may not use this host, or nil when it is the same user's program at the host's own path.
func refusal(of client: Int32, host: String?) -> String? {
    var uid: uid_t = 0, gid: gid_t = 0, pid: pid_t = 0, size = socklen_t(MemoryLayout<pid_t>.size)
    guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { return "a program of another user" }
    guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0,
          let peer = executablePath(of: pid) else { return "an unknown program" }
    return peer == host ? nil : peer
}

/// Runs `operation` with the socket folder locked, so that binding one socket and removing another never interleave.
private func withSocketFolder<T>(_ folder: URL, _ operation: () throws -> T) throws -> T {
    let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard directory >= 0 else { throw BrowserError(.browser, "Could not open the socket folder \(folder.path).") }
    defer { close(directory) }
    guard flock(directory, LOCK_EX) == 0 else { throw BrowserError(.browser, "Could not lock the socket folder \(folder.path).") }
    return try operation()
}

/// The listening socket of one Chrome profile's host. It replaces only a socket of the same profile (an earlier host of
/// that profile), and on close removes the path only while it is still its own.
final class ProfileListener {
    let path: URL, fd: Int32
    private let inode: ino_t

    init(folder: URL, profile: String) throws {
        let path = try profileSocket(folder, profile: profile)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw BrowserError(.browser, "Could not make the extension socket.") }
        do {
            self.inode = try withSocketFolder(folder) {
                unlink(path.path)
                guard socketAddress(path, { bind(fd, $0, $1) }) == 0 else { throw BrowserError(.browser, "Could not bind the extension socket \(path.path).") }
                var info = stat()
                guard chmod(path.path, 0o600) == 0, listen(fd, 16) == 0, lstat(path.path, &info) == 0 else {
                    unlink(path.path); throw BrowserError(.browser, "Could not listen on the extension socket \(path.path).")
                }
                return info.st_ino
            }
        } catch { Darwin.close(fd); throw error }
        (self.path, self.fd) = (path, fd)
    }

    func close() {
        _ = try? withSocketFolder(path.deletingLastPathComponent()) {
            var info = stat()
            if lstat(path.path, &info) == 0, info.st_ino == inode { unlink(path.path) }
        }
        Darwin.close(fd)
    }
}

/// Relays requests from BrowserHub clients on the profile's socket to the extension, and the extension's answers back.
/// Chrome is on `input` and `output` (standard input and output for a real host). The first message from the extension
/// is `{"hello": {"profile": …}}`; the socket exists only after it.
public final class NativeHostRelay {
    private let input: Int32, output: Int32, folder: URL
    private let lock = NSLock()
    private var waiting: [String: Int32] = [:]
    private var listener: ProfileListener?
    /// The path a client's executable must have; nil accepts no client.
    private let allowedClient: String?

    /// Clients must be this process's own executable.
    public convenience init(input: Int32, output: Int32, folder: URL) {
        self.init(input: input, output: output, folder: folder, allowedClient: executablePath(of: getpid()))
    }
    init(input: Int32, output: Int32, folder: URL, allowedClient: String?) {
        (self.input, self.output, self.folder, self.allowedClient) = (input, output, folder, allowedClient)
    }

    /// The socket the relay listens on, once the extension said hello.
    public var socketPath: URL? { lock.withLock { listener?.path } }

    private func readMessage() -> Data? {
        guard let header = readExactly(input, 4), let length = try? NativeMessaging.length(header) else { return nil }
        return length == 0 ? Data() : readExactly(input, length)
    }

    /// Runs until Chrome closes the connection or breaks the protocol, then removes its own socket.
    public func run() {
        guard let first = readMessage(), let profile = parseJSONDict(first)?.dict("hello")?.str("profile"),
              let listener = try? ProfileListener(folder: folder, profile: profile) else { return }
        lock.withLock { self.listener = listener }
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(listener.fd, nil, nil)
                if client < 0 { if errno == EBADF || errno == EINVAL { return }; continue }
                var on: Int32 = 1; setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { self.serve(client) }
            }
        }
        while let message = readMessage() {
            guard let id = parseJSONDict(message)?.str("id"), let client = lock.withLock({ waiting.removeValue(forKey: id) }) else { continue }
            _ = writeAll(client, message + Data([0x0a]))
        }
        listener.close()
    }

    private func serve(_ client: Int32) {
        defer { lock.withLock { waiting = waiting.filter { $0.value != client } }; close(client) }
        let reader = BoundedLineReader(client, limit: NativeMessaging.maxToChrome)
        if let peer = refusal(of: client, host: allowedClient) {
            if let line = reader.nextLine() {
                let error = "The BrowserHub extension host refused \(peer): only BrowserHub at \(allowedClient ?? "its own path") may use the extension. Run scripts/install-extension.sh with the browserctl that your MCP server uses."
                _ = writeAll(client, (encodeJSON(["id": parseJSONDict(line)?.str("id") ?? "", "error": error, "kind": "refused"]) ?? Data()) + Data([0x0a]))
            }
            return
        }
        while let line = reader.nextLine() {
            guard let id = parseJSONDict(line)?.str("id") else { continue }
            do {
                let frame = try NativeMessaging.frame(line)
                let sent = lock.withLock { waiting[id] = client; return writeAll(output, frame) }
                if !sent { return }
            } catch {
                _ = writeAll(client, (encodeJSON(["id": id, "error": "\(error)", "kind": "invalidRequest"]) ?? Data()) + Data([0x0a]))
            }
        }
    }
}

/// `browserctl --native-host`: Chrome starts it for the BrowserHub extension. It accepts only the BrowserHub origin.
public func runNativeHost(arguments: [String] = CommandLine.arguments, home: BrowserHome = .standard) -> Never {
    signal(SIGPIPE, SIG_IGN)
    if let origin = arguments.dropFirst().first, origin.hasPrefix("chrome-extension://"), origin != NativeMessaging.origin { exit(1) }
    NativeHostRelay(input: STDIN_FILENO, output: STDOUT_FILENO, folder: home.chromeSockets).run()
    exit(0)
}
