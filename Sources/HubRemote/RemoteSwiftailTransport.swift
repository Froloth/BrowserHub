internal import ABSystem
internal import Darwin
internal import Foundation
internal import Swiftail
internal import SwiftailBase
internal import Synchronization

enum RemoteSwiftailError: Error, Equatable, CustomStringConvertible {
    /// Another process runs the node of this BrowserHub home; two copies of one identity would fight over it.
    case nodeInUse(String)
    case notDirectory(String)
    case node(String)

    var description: String {
        switch self {
        case .nodeInUse(let path): "another `browserctl remote serve` runs the Swiftail node (\(path) is locked)"
        case .notDirectory(let path): "\(path) is not a directory"
        case .node(let reason): "the Swiftail node could not start: \(reason)"
        }
    }
}

/// One tailnet TCP connection of the in-process Swiftail node under ``RemoteFrameStream``. Writes run in call order
/// on one task; ``cancel()`` closes the connection once, which wakes a waiting read and a blocked write.
final class TailnetByteTransport: RemoteByteTransport {
    private struct PendingWrite: Sendable {
        var bytes: Data
        var completion: @Sendable ((any Error)?) -> Void
    }

    private static let readLimit = 65_536
    private let connection: TailnetConnection
    private let writes: AsyncStream<PendingWrite>.Continuation
    private let cancelled = Mutex(false)

    init(_ connection: TailnetConnection) {
        self.connection = connection
        let (queue, continuation) = AsyncStream<PendingWrite>.makeStream()
        writes = continuation
        Task {
            for await write in queue {
                do {
                    try await connection.write([UInt8](write.bytes))
                    write.completion(nil)
                } catch {
                    write.completion(error)
                }
            }
        }
    }

    deinit {
        cancel()
    }

    func start() {}

    /// Ends the connection once. Writes already queued complete with an error once the connection is closed.
    func cancel() {
        let first = cancelled.withLock { cancelled in
            defer { cancelled = true }
            return !cancelled
        }
        guard first else { return }
        writes.finish()
        Task { [connection] in await connection.close() }
    }

    func receive() async throws -> Data? {
        guard !cancelled.withLock({ $0 }) else { throw POSIXError(.ECANCELED) }
        guard let bytes = try await connection.read(upTo: Self.readLimit) else { return nil }
        return Data(bytes)
    }

    func send(_ bytes: Data, completion: @escaping @Sendable ((any Error)?) -> Void) {
        if case .terminated = writes.yield(PendingWrite(bytes: bytes, completion: completion)) {
            completion(POSIXError(.ECANCELED))
        }
    }
}

/// The in-process Swiftail node of `browserctl remote serve`: it logs in to the tailnet over outbound WireGuard and
/// DERP, records where it is reachable in `remote-swiftail.json`, and hands every connection on its tailnet port to
/// ``RemoteBridgeServer/accept(transport:)``. Its identity stays in `BROWSERHUB_HOME/swiftail`, which nothing here
/// deletes.
actor RemoteSwiftailHost {
    struct Settings: Sendable, Equatable {
        var hostname: String
        var authKey: String?
        var port: UInt16
    }

    static let lockFileName = "remote-swiftail.lock"

    let store: RemoteHostStore
    let settings: Settings
    let server: RemoteBridgeServer
    private let report: @Sendable (String) -> Void
    private var node: TailnetNode?
    private var lockDescriptor: Int32?
    private var runner: Task<NodeError?, Never>?
    private var watcher: Task<Void, Never>?
    private var listener: TailnetListener?
    private var acceptor: Task<Void, Never>?
    private var recorded: RemoteSwiftailEndpoint?
    private var stopping = false
    private var listenFailure: String?

    init(
        store: RemoteHostStore, settings: Settings, server: RemoteBridgeServer,
        report: @escaping @Sendable (String) -> Void
    ) {
        self.store = store
        self.settings = settings
        self.server = server
        self.report = report
    }

    /// Prepares the state folder, claims it for this process and starts the node. Returns at once: the node logs in
    /// and starts listening in the background, and reports each step.
    func start() throws {
        try PrivateDirectory.ensure(store.directory)
        try Self.prepareStateDirectory(store.swiftailStatePath)
        let lock = try Self.claim(store.directory + "/" + Self.lockFileName)
        let configuration = NodeConfiguration(
            stateDirectory: URL(fileURLWithPath: store.swiftailStatePath, isDirectory: true),
            hostname: settings.hostname, authKey: settings.authKey)
        let started: TailnetNode
        do {
            started = try TailnetNode(configuration: configuration, device: .inProcess)
        } catch {
            Darwin.close(lock)
            throw RemoteSwiftailError.node(String(describing: error))
        }
        node = started
        lockDescriptor = lock
        runner = Task {
            do throws(NodeError) {
                try await started.run()
                return nil
            } catch {
                return error
            }
        }
        watcher = Task {
            for await event in started.events { await self.handle(event) }
        }
    }

    /// Returns when the node stopped, with why if it failed or could not listen.
    func waitUntilStopped() async -> String? {
        guard let runner else { return nil }
        return await runner.value.map { String(describing: $0) } ?? listenFailure
    }

    /// Stops accepting, hands every session back (``RemoteBridgeServer/stop()``), then stops the node. Safe to call
    /// more than once. `remote-swiftail.json` stays: the node keeps its name and addresses for the next run.
    func stop() async {
        stopping = true
        let open = listener
        listener = nil
        await open?.close()
        acceptor?.cancel()
        acceptor = nil
        await server.stop()
        runner?.cancel()
        _ = await runner?.value
        watcher?.cancel()
        watcher = nil
        node = nil
        if let lockDescriptor { Darwin.close(lockDescriptor) }
        lockDescriptor = nil
    }

    private func handle(_ event: NodeEvent) async {
        switch event {
        case .stateChanged(.needsLogin(let url)):
            report("Swiftail login required: \(url.absoluteString)")
        case .stateChanged(.needsMachineAuth):
            report("Swiftail waiting for Tailscale machine authorization.")
        case .stateChanged(.running), .statusChanged:
            await refresh()
        default:
            break
        }
    }

    /// While the node runs: records its endpoint when it changed, and listens once.
    private func refresh() async {
        guard let current = node, !stopping else { return }
        let status = await current.status
        guard status.state == .running, !stopping else { return }
        record(status)
        if listener == nil { await listen(on: current) }
    }

    private func record(_ status: NodeStatus) {
        let endpoint = RemoteSwiftailEndpoint(
            fqdn: status.fqdn, addresses: status.addresses.map(\.description), hostname: settings.hostname,
            port: settings.port, updatedAt: Date())
        guard endpoint.fqdn != recorded?.fqdn || endpoint.addresses != recorded?.addresses else { return }
        do {
            try store.saveSwiftailEndpoint(endpoint)
            recorded = endpoint
            report("Swiftail running as \(endpoint.offerHosts.joined(separator: ", ")).")
        } catch {
            report("Swiftail could not write \(store.swiftailEndpointPath): \(error)")
        }
    }

    /// Listens on the tailnet port. A failure stops the node, so `serve` ends instead of listening nowhere.
    private func listen(on node: TailnetNode) async {
        let port = settings.port
        do {
            let opened = try await node.listen(port: port)
            guard !stopping else {
                await opened.close()
                return
            }
            listener = opened
            let bridge = server
            acceptor = Task.detached {
                for await connection in opened { bridge.accept(transport: TailnetByteTransport(connection)) }
            }
            report("Swiftail listening on tailnet port \(port).")
        } catch {
            listenFailure = "could not listen on tailnet port \(port): \(error)"
            runner?.cancel()
        }
    }

    /// Creates the folder with mode `0700`, or takes the one there: a directory of this user, never a symbolic link.
    static func prepareStateDirectory(_ path: String) throws {
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else {
            throw RemoteFileError.system(function: "mkdir", path: path, code: errno)
        }
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { throw RemoteFileError.symlink(path) }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            let code = errno
            if code == ELOOP { throw RemoteFileError.symlink(path) }
            if code == ENOTDIR { throw RemoteSwiftailError.notDirectory(path) }
            throw RemoteFileError.system(function: "open", path: path, code: code)
        }
        defer { Darwin.close(descriptor) }
        guard fstat(descriptor, &info) == 0 else {
            throw RemoteFileError.system(function: "fstat", path: path, code: errno)
        }
        guard info.st_uid == getuid() else { throw RemoteFileError.wrongOwner(path) }
        guard fchmod(descriptor, 0o700) == 0 else {
            throw RemoteFileError.system(function: "fchmod", path: path, code: errno)
        }
    }

    /// An exclusive lock for this process's lifetime, so a second `serve` cannot start the same node.
    static func claim(_ path: String) throws -> Int32 {
        let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw RemoteFileError.system(function: "open", path: path, code: errno) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            Darwin.close(descriptor)
            if code == EWOULDBLOCK { throw RemoteSwiftailError.nodeInUse(path) }
            throw RemoteFileError.system(function: "flock", path: path, code: code)
        }
        return descriptor
    }
}
