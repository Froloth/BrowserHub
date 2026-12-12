// A second protocol on the BrowserHub daemon's socket: the automated Chrome engine's JSON-RPC (BH-7.3). The
// daemon keeps the lock, the socket, the peer check and the lifetime; the extension serves the connections
// whose first line it claims. BrowserKit does not know what the extension runs.
import Darwin
import Foundation

public protocol DaemonExtension: AnyObject {
    /// Called once the daemon holds its lock, before it accepts a connection. `coordination` is the daemon's
    /// write queue. `exit` closes the socket and ends the process; call it once the extension has stopped.
    func start(coordination: QueueCoordination, exit: @escaping @Sendable () -> Never)
    /// Whether a connection whose first line is `line` belongs to the extension.
    func claims(_ line: Data) -> Bool
    /// Serves a claimed connection until it ends. The extension owns `fd` from then on and closes it.
    func serve(_ fd: Int32)
    /// True while the daemon must stay up although no client is connected, such as with a browser open.
    var keepsDaemonAlive: Bool { get }
    /// Called once, before the daemon exits for being idle.
    func stop()
    /// Engines the extension adds to the `browser` tool, by engine name.
    var hostedEngines: [String: HostedEngine] { get }
}
public extension DaemonExtension {
    var hostedEngines: [String: HostedEngine] { [:] }
}

/// The first line a client sent, read without taking it off the socket, or nil when the client closed first.
/// The line is at most 64 KiB; a longer one is returned cut.
func peekFirstLine(_ fd: Int32) -> Data? {
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = recv(fd, &buffer, buffer.count, MSG_PEEK)
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { return nil }
        if let newline = buffer[0..<n].firstIndex(of: 0x0a) { return Data(buffer[0..<newline]) }
        if n == buffer.count { return Data(buffer) }
        // Wait for more bytes without spinning: poll wakes when the client sends or closes.
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&p, 1, 50)
    }
}

/// Takes the daemon lock on `fd`, waiting up to `seconds` for a daemon that is shutting down to let it go.
func lockDaemon(_ fd: Int32, waitingUpTo seconds: Double) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        if Date() >= deadline { return false }
        usleep(50_000)
    }
    return true
}
