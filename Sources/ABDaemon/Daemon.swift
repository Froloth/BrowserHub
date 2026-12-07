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

    public static let idleEnvironmentKey = "FROLOTH_BROWSER_DAEMON_IDLE_SECONDS"
    public static let defaultIdleExit: Duration = .seconds(300)
    public static let sessionIdleEnvironmentKey = "FROLOTH_BROWSER_SESSION_IDLE_SECONDS"
    public static let defaultSessionIdle: Duration = .seconds(1800)

    public init(paths: AppPaths, buildID: String, environment: [String: String]) throws(ABError) {
        self.paths = paths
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
}

public enum Daemon {
    /// Runs the daemon until shutdown is requested or it has been idle long enough.
    /// Returns the process exit code.
    public static func run(configuration: DaemonConfiguration, shutdown: ShutdownRequest) async -> Int32 {
        let paths = configuration.paths
        guard let instanceLock = await acquireInstanceLock(paths: paths) else { return 1 }
        // The lock is held until this function returns.
        defer { withExtendedLifetime(instanceLock) {} }

        // This daemon owns the home now and has no session yet: whatever is there is a leftover.
        await Janitor.sweep(paths: paths, log: log)

        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let sessions = SessionManager(paths: paths, environment: configuration.environment, group: group)
        let activity = Activity()
        let router = Router(configuration: configuration, sessions: sessions, shutdown: shutdown)

        guard let server = await listen(paths: paths, group: group) else { return 1 }
        log("listening pid=\(CurrentProcess.pid) build=\(configuration.buildID)")

        await withTaskGroup(of: Void.self) { tasks in
            tasks.addTask {
                await acceptConnections(server, router: router, activity: activity)
            }
            tasks.addTask {
                for await _ in shutdown.stream { return }
            }
            tasks.addTask {
                await waitUntilIdle(sessions: sessions, activity: activity, after: configuration.idleExitAfter)
            }
            tasks.addTask {
                await closeIdleSessions(sessions, after: configuration.sessionIdleAfter)
            }
            await tasks.next()
            tasks.cancelAll()
        }

        log("shutting down")
        await sessions.closeAll()
        await sessions.closeEventHubs()
        try? FileManager.default.removeItem(atPath: paths.socketPath)
        try? await group.shutdownGracefully()
        return 0
    }

    /// Creates the home directories and takes the instance lock. Returns nil, after logging why,
    /// when startup fails or another daemon owns the home.
    private static func acquireInstanceLock(paths: AppPaths) async -> FileLock? {
        do {
            try PrivateDirectory.ensure(paths.home)
            try PrivateDirectory.ensure(paths.runDirectory)
            try PrivateDirectory.ensure(paths.logsDirectory)
            try PrivateDirectory.ensure(paths.sessionsDirectory)
            try PrivateDirectory.ensure(paths.profilesDirectory)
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

    private static func acceptConnections(
        _ server: NIOAsyncChannel<FrameChannel, Never>,
        router: Router,
        activity: Activity
    ) async {
        do {
            try await server.executeThenClose { clients in
                try await withThrowingDiscardingTaskGroup { connections in
                    for try await client in clients {
                        connections.addTask {
                            await serve(client, router: router, activity: activity)
                        }
                    }
                }
            }
        } catch is CancellationError {
        } catch {
            log("accept loop ended: \(error)")
        }
    }

    private static func serve(_ client: FrameChannel, router: Router, activity: Activity) async {
        activity.connectionOpened()
        defer { activity.connectionClosed() }
        // A client that disconnects or sends garbage only ends its own connection.
        try? await client.executeThenClose { inbound, outbound in
            // An event stream runs beside the read loop, so a client that hangs up ends it at once.
            try await withThrowingDiscardingTaskGroup { streams in
                var greeted = false
                var streaming = false
                for try await frame in inbound {
                    activity.touch()
                    guard !streaming else { continue }
                    let reply = await router.respond(to: frame, greeted: &greeted)
                    try await outbound.write(try RPCCodec.encode(reply.response))
                    if reply.shutdownAfterwards {
                        router.shutdown.trigger()
                    }
                    if let plan = reply.stream {
                        streaming = true
                        streams.addTask { await EventStreamer.run(plan, outbound: outbound) }
                    }
                }
                streams.cancelAll()
            }
        }
    }

    private static func waitUntilIdle(sessions: SessionManager, activity: Activity, after limit: Duration) async {
        let clock = ContinuousClock()
        let pollInterval = min(limit / 4, .seconds(5))
        while !Task.isCancelled {
            try? await clock.sleep(for: pollInterval)
            guard await sessions.isEmpty, activity.isIdle(for: limit, now: clock.now) else { continue }
            log("idle for \(limit); exiting")
            return
        }
    }

    /// Runs until cancelled.
    private static func closeIdleSessions(_ sessions: SessionManager, after limit: Duration) async {
        let clock = ContinuousClock()
        let pollInterval = min(limit / 4, .seconds(5))
        while !Task.isCancelled {
            guard (try? await clock.sleep(for: pollInterval)) != nil else { return }
            for id in await sessions.closeIdle(after: limit, now: clock.now) {
                log("closed session \(id): not used for \(limit)")
            }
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
}
