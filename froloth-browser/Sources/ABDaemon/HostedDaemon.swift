public import ABCore
internal import ABProtocol
internal import ABSystem
internal import ABTransport
internal import Foundation
internal import NIOCore
public import NIOPosix

/// The automated Chrome engine without a lock or socket of its own: sessions, profiles, the control lease
/// between a person and the agent, and the JSON-RPC commands of `froloth-browser`. The `browserctl` daemon
/// owns the lock, the socket and its lifetime, and hands over each connection whose first line is
/// JSON-RPC.
public final class HostedDaemon: Sendable {
    public let configuration: DaemonConfiguration
    public let group: MultiThreadedEventLoopGroup
    let sessions: SessionManager
    let router: Router
    let activity = Activity()
    private let background: Task<Void, Never>

    private init(
        configuration: DaemonConfiguration, group: MultiThreadedEventLoopGroup, sessions: SessionManager,
        router: Router
    ) {
        self.configuration = configuration
        self.group = group
        self.sessions = sessions
        self.router = router
        background = Task {
            await Self.closeIdleSessions(sessions, after: configuration.sessionIdleAfter)
        }
    }

    /// Prepares the home after the caller took the instance lock: creates its folders, clears what a
    /// previous daemon left behind, and copies the named profiles of the retired froloth-browserd home.
    /// `shutdown` is triggered by `daemon.stop`.
    public static func start(
        configuration: DaemonConfiguration, shutdown: ShutdownRequest, turns: (any WriteTurns)?
    ) async throws(ABError) -> HostedDaemon {
        let paths = configuration.paths
        do {
            for directory in [
                paths.home, paths.runDirectory, paths.logsDirectory, paths.sessionsDirectory, paths.profilesDirectory
            ] {
                try PrivateDirectory.ensure(directory)
            }
        } catch {
            throw ABError(.internalError, "cannot create \(paths.home): \(error)")
        }
        // This daemon owns the home now and has no session yet: whatever is there is a leftover.
        await Janitor.sweep(paths: paths, log: Daemon.log)
        if let retiredHome = configuration.retiredHome {
            for line in ProfileMigration.copyProfiles(from: retiredHome, to: paths.profilesDirectory) {
                Daemon.log(line)
            }
        }
        let eventLoops = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let manager = SessionManager(
            paths: paths, environment: configuration.environment, group: eventLoops,
            retiredHome: configuration.retiredHome)
        var commands = Router(configuration: configuration, sessions: manager, shutdown: shutdown)
        commands.turns = turns
        return HostedDaemon(configuration: configuration, group: eventLoops, sessions: manager, router: commands)
    }

    /// Serves a connected socket that the caller accepted, until the client hangs up. NIO owns `descriptor`
    /// from then on. `peer` is the process at the other end, read from the socket.
    public func serve(socket descriptor: CInt, peer: PeerProcess?) async {
        let channel: FrameChannel
        do {
            channel = try await FramedChannels.adopt(
                group: group, socket: descriptor, framing: .ndjson(maxFrameLength: WireLimits.maxFrameLength))
        } catch {
            Daemon.log("cannot take over a connection: \(error)")
            close(descriptor)
            return
        }
        await serve(channel, peer: peer)
    }

    func serve(_ client: FrameChannel, peer: PeerProcess?) async {
        activity.connectionOpened()
        defer { activity.connectionClosed() }
        var connection = ConnectionState(peer: peer)
        // A client that disconnects or sends garbage only ends its own connection.
        try? await client.executeThenClose { inbound, outbound in
            // An event stream runs beside the read loop, so a client that hangs up ends it at once.
            try await withThrowingDiscardingTaskGroup { streams in
                var streaming = false
                for try await frame in inbound {
                    activity.touch()
                    guard !streaming else { continue }
                    let reply = await router.respond(to: frame, connection: &connection)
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
        if let holder = connection.holder, let turns = router.turns {
            await turns.giveAll(by: holder.session)
        }
    }

    /// True while a browser session is open or a client is connected: the daemon must stay up.
    public var hasWork: Bool {
        get async {
            if activity.hasOpenConnections { return true }
            return await !sessions.isEmpty
        }
    }

    /// True when no session is open and no client has been seen for `limit`.
    public func isIdle(for limit: Duration) async -> Bool {
        guard await sessions.isEmpty else { return false }
        return activity.isIdle(for: limit, now: ContinuousClock().now)
    }

    /// Closes every browser session and its event streams. Call once, as the daemon exits.
    public func stop() async {
        background.cancel()
        await sessions.closeAll()
        await sessions.closeEventHubs()
        try? await group.shutdownGracefully()
    }

    private static func closeIdleSessions(_ sessions: SessionManager, after limit: Duration) async {
        let clock = ContinuousClock()
        let pollInterval = min(limit / 4, .seconds(5))
        while !Task.isCancelled {
            guard (try? await clock.sleep(for: pollInterval)) != nil else { return }
            for id in await sessions.closeIdle(after: limit, now: clock.now) {
                Daemon.log("closed session \(id): not used for \(limit)")
            }
        }
    }
}
