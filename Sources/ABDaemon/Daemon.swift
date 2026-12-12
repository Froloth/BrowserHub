public import ABCore
internal import ABProtocol
internal import ABSystem
internal import ABTransport
internal import Foundation
internal import NIOCore
internal import NIOPosix
internal import Synchronization

public struct DaemonConfiguration: Sendable {
    public var paths: AppPaths
    /// Identifies this daemon build to clients, which restart a daemon built from other code.
    public var buildID: String
    public var environment: [String: String]
    /// The daemon exits after this long with no session and no client.
    public var idleExitAfter: Duration
    /// A session is closed after this long without a command.
    public var sessionIdleAfter: Duration
    /// The home of the retired froloth-browserd, whose named profiles are copied into `paths` once. Nil
    /// leaves profiles alone, as tests do.
    public var retiredHome: String?

    public static let idleEnvironmentKey = "BROWSERHUB_DAEMON_IDLE_SECONDS"
    /// BrowserKit's daemon exits 60 s after its last client; with no browser session the merged daemon
    /// does the same.
    public static let defaultIdleExit: Duration = .seconds(60)
    public static let sessionIdleEnvironmentKey = "BROWSERHUB_SESSION_IDLE_SECONDS"
    public static let defaultSessionIdle: Duration = .seconds(1800)

    public init(
        paths: AppPaths, buildID: String, environment: [String: String], retiredHome: String? = nil
    ) throws(ABError) {
        self.paths = paths
        self.retiredHome = retiredHome
        self.buildID = buildID
        self.environment = environment
        self.idleExitAfter = try Self.seconds(Self.idleEnvironmentKey, in: environment, default: Self.defaultIdleExit)
        self.sessionIdleAfter = try Self.seconds(
            Self.sessionIdleEnvironmentKey, in: environment, default: Self.defaultSessionIdle)
    }

    /// Reads a time setting. The value must be a whole number of seconds from 1 to 86400.
    static func seconds(
        _ key: String, in environment: [String: String], default fallback: Duration
    ) throws(ABError) -> Duration {
        guard let raw = environment[key], !raw.isEmpty else { return fallback }
        guard let seconds = Int(raw), (1...86_400).contains(seconds) else {
            throw ABError(.invalidArguments, "\(key) must be a whole number from 1 to 86400")
        }
        return .seconds(seconds)
    }
}

/// Lets signal handlers and RPC handlers ask the daemon to shut down.
public struct ShutdownRequest: Sendable {
    let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    public init() {
        (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public func trigger() {
        continuation.yield()
    }

    /// Returns once shutdown is requested. One caller waits; the daemon that owns the process.
    public func requested() async {
        for await _ in stream { return }
    }
}

/// A daemon that owns its own lock and socket. The `browserctl` daemon hosts the same engine with
/// `HostedDaemon` on BrowserKit's socket instead; this runner keeps in-process tests on one process.
public enum Daemon {
    /// Runs the daemon until shutdown is requested or it has been idle long enough.
    /// Returns the process exit code.
    public static func run(configuration: DaemonConfiguration, shutdown: ShutdownRequest) async -> Int32 {
        let paths = configuration.paths
        guard let instanceLock = await acquireInstanceLock(paths: paths) else { return 1 }
        // The lock is held until this function returns.
        defer { withExtendedLifetime(instanceLock) {} }

        let hosted: HostedDaemon
        do {
            hosted = try await HostedDaemon.start(configuration: configuration, shutdown: shutdown, turns: nil)
        } catch {
            log("startup failed: \(error.message)")
            return 1
        }
        guard let server = await listen(paths: paths, group: hosted.group) else {
            await hosted.stop()
            return 1
        }
        log("listening pid=\(CurrentProcess.pid) build=\(configuration.buildID)")

        await withTaskGroup(of: Void.self) { tasks in
            tasks.addTask {
                await acceptConnections(server, hosted: hosted)
            }
            tasks.addTask {
                for await _ in shutdown.stream { return }
            }
            tasks.addTask {
                await waitUntilIdle(hosted, after: configuration.idleExitAfter)
            }
            await tasks.next()
            tasks.cancelAll()
        }

        await hosted.stop()
        try? FileManager.default.removeItem(atPath: paths.socketPath)
        return 0
    }

    /// Takes the instance lock. Returns nil, after logging why, when another daemon owns the home.
    private static func acquireInstanceLock(paths: AppPaths) async -> FileLock? {
        do {
            try PrivateDirectory.ensure(paths.home)
            // A daemon that is shutting down still holds the lock for a moment, so wait for it briefly.
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(10)
            var acquired = try FileLock.tryAcquire(path: paths.instanceLockPath)
            while acquired == nil, clock.now < deadline {
                try await clock.sleep(for: .milliseconds(50))
                acquired = try FileLock.tryAcquire(path: paths.instanceLockPath)
            }
            guard let acquired else {
                log("another daemon already owns \(paths.home); exiting")
                return nil
            }
            return acquired
        } catch {
            log("startup failed: \(error)")
            return nil
        }
    }

    private static func listen(
        paths: AppPaths,
        group: MultiThreadedEventLoopGroup
    ) async -> NIOAsyncChannel<FrameChannel, Never>? {
        do {
            let server = try await FramedChannels.listen(
                group: group, unixDomainSocketPath: paths.socketPath,
                framing: .ndjson(maxFrameLength: WireLimits.maxFrameLength))
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.socketPath)
            return server
        } catch {
            log("cannot listen on the socket: \(error)")
            return nil
        }
    }

    private static func acceptConnections(_ server: NIOAsyncChannel<FrameChannel, Never>, hosted: HostedDaemon) async {
        do {
            try await server.executeThenClose { clients in
                try await withThrowingDiscardingTaskGroup { connections in
                    for try await client in clients {
                        connections.addTask {
                            await hosted.serve(client, peer: nil)
                        }
                    }
                }
            }
        } catch is CancellationError {
        } catch {
            log("accept loop ended: \(error)")
        }
    }

    private static func waitUntilIdle(_ hosted: HostedDaemon, after limit: Duration) async {
        let clock = ContinuousClock()
        let pollInterval = min(limit / 4, .seconds(5))
        while !Task.isCancelled {
            try? await clock.sleep(for: pollInterval)
            guard await hosted.isIdle(for: limit) else { continue }
            log("idle for \(limit); exiting")
            return
        }
    }

    static func log(_ message: String) {
        let line = "\(Date().ISO8601Format()) \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}

/// Tracks client activity for the idle-exit decision.
final class Activity: Sendable {
    private struct State {
        var openConnections = 0
        var lastActivity = ContinuousClock().now
    }

    private let state = Mutex(State())

    func connectionOpened() {
        state.withLock { state in
            state.openConnections += 1
            state.lastActivity = ContinuousClock().now
        }
    }

    func connectionClosed() {
        state.withLock { state in
            state.openConnections -= 1
            state.lastActivity = ContinuousClock().now
        }
    }

    func touch() {
        state.withLock { $0.lastActivity = ContinuousClock().now }
    }

    func isIdle(for limit: Duration, now: ContinuousClock.Instant) -> Bool {
        state.withLock { $0.openConnections == 0 && now - $0.lastActivity >= limit }
    }

    var hasOpenConnections: Bool {
        state.withLock { $0.openConnections > 0 }
    }
}
