public import ABCore
public import ABProtocol
internal import ABSystem
internal import ABTransport
internal import BrowserKit
internal import Foundation
internal import NIOCore
public import NIOPosix

public struct DaemonClientConfiguration: Sendable {
    public var paths: AppPaths
    /// Absolute path of the `browserctl` binary that belongs to this client. It runs the daemon as
    /// `browserctl daemon`.
    public var daemonExecutable: String
    public var environment: [String: String]
    public var startTimeout: Duration

    public init(
        paths: AppPaths,
        daemonExecutable: String,
        environment: [String: String],
        startTimeout: Duration = .seconds(10)
    ) {
        self.paths = paths
        self.daemonExecutable = daemonExecutable
        self.environment = environment
        self.startTimeout = startTimeout
    }
}

/// One open connection to the daemon. Requests are sent one at a time.
public final class DaemonConnection {
    public let hello: HelloResult
    var inbound: NIOAsyncChannelInboundStream<[UInt8]>.AsyncIterator
    let outbound: NIOAsyncChannelOutboundWriter<[UInt8]>
    var nextID = 1

    init(
        hello: HelloResult,
        inbound: NIOAsyncChannelInboundStream<[UInt8]>.AsyncIterator,
        outbound: NIOAsyncChannelOutboundWriter<[UInt8]>
    ) {
        self.hello = hello
        self.inbound = inbound
        self.outbound = outbound
    }

    public func call<Result: Decodable>(_ method: RPCMethod, as type: Result.Type) async throws(ABError) -> Result {
        try await call(method, encodedParams: nil, as: type)
    }

    public func call<Result: Decodable>(
        _ method: RPCMethod,
        params: some Encodable,
        as type: Result.Type
    ) async throws(ABError) -> Result {
        try await call(method, encodedParams: try Self.encodeParams(params), as: type)
    }

    private func call<Result: Decodable>(
        _ method: RPCMethod,
        encodedParams: JSONValue?,
        as type: Result.Type
    ) async throws(ABError) -> Result {
        nextID += 1
        let value = try await Self.roundTrip(
            RPCRequest(id: nextID, method: method.rawValue, params: encodedParams),
            inbound: &inbound, outbound: outbound)
        do {
            return try value.decode(type)
        } catch {
            throw ABError(.daemonUnreachable, "unexpected result shape for \(method.rawValue)")
        }
    }

    private static func encodeParams(_ params: some Encodable) throws(ABError) -> JSONValue {
        do {
            return try JSONValue(encoding: params)
        } catch {
            throw ABError(.internalError, "cannot encode request params")
        }
    }

    /// Sends hello as the first request of a new connection and returns the daemon's answer.
    /// Failures other than `ABError` are left for the caller to classify.
    static func greet(
        inbound: inout NIOAsyncChannelInboundStream<[UInt8]>.AsyncIterator,
        outbound: NIOAsyncChannelOutboundWriter<[UInt8]>
    ) async throws -> HelloResult {
        // The same identity BrowserHub's own clients send, so both stand in one write queue.
        let identity = SessionIdentity.detect()
        let params = try JSONValue(
            encoding: HelloParams(
                protocolVersion: ProtocolVersion.current, clientBuild: BuildIdentity.version,
                agent: identity.agent, agentSession: identity.session,
                project: identity.project.isEmpty ? nil : identity.project))
        let value = try await roundTrip(
            RPCRequest(id: 1, method: RPCMethod.hello.rawValue, params: params),
            inbound: &inbound, outbound: outbound)
        return try value.decode(HelloResult.self)
    }

    static func roundTrip(
        _ request: RPCRequest,
        inbound: inout NIOAsyncChannelInboundStream<[UInt8]>.AsyncIterator,
        outbound: NIOAsyncChannelOutboundWriter<[UInt8]>
    ) async throws(ABError) -> JSONValue {
        let frame: [UInt8]?
        do {
            try await outbound.write(try RPCCodec.encode(request))
            frame = try await inbound.next()
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.daemonUnreachable, "lost the connection to the daemon", retryable: true)
        }
        guard let frame else {
            throw ABError(.daemonUnreachable, "the daemon closed the connection", retryable: true)
        }
        let response = try RPCCodec.decodeResponse(frame)
        guard response.id == request.id else {
            throw ABError(.daemonUnreachable, "the daemon answered a different request")
        }
        return try response.get()
    }
}

public struct DaemonClient: Sendable {
    public var configuration: DaemonClientConfiguration
    private let group: MultiThreadedEventLoopGroup
    private let clock = ContinuousClock()

    public init(configuration: DaemonClientConfiguration, group: MultiThreadedEventLoopGroup) {
        self.configuration = configuration
        self.group = group
    }

    /// Runs `body` with a greeted connection.
    ///
    /// With `autoStart` the daemon is started when it is not running, and a daemon left over
    /// from another build is replaced as long as it has no sessions.
    /// Returns nil only when `autoStart` is false and no daemon is running.
    public func withConnection<Result: Sendable>(
        autoStart: Bool,
        _ body: (DaemonConnection) async throws(ABError) -> Result
    ) async throws(ABError) -> Result? {
        let expectedBuild = BuildIdentity.ofExecutable(atPath: configuration.daemonExecutable)
        var replacedStaleDaemon = false
        while true {
            guard let channel = try await connect(autoStart: autoStart) else { return nil }
            let outcome: Outcome<Result>
            do {
                outcome = try await channel.executeThenClose { inbound, outbound -> Outcome<Result> in
                    var iterator = inbound.makeAsyncIterator()
                    let hello = try await DaemonConnection.greet(inbound: &iterator, outbound: outbound)
                    let connection = DaemonConnection(hello: hello, inbound: iterator, outbound: outbound)
                    if autoStart, hello.daemonBuild != expectedBuild {
                        guard hello.sessionCount == 0, !replacedStaleDaemon else {
                            throw ABError(
                                .protocolMismatch,
                                "the running daemon is from another build and has \(hello.sessionCount) session(s)",
                                hint: "close the sessions, then run `froloth-browser daemon stop`")
                        }
                        _ = try await connection.call(.daemonStop, as: Acknowledgement.self)
                        return .staleDaemonStopped
                    }
                    return .finished(try await body(connection))
                }
            } catch let error as ABError {
                throw error
            } catch {
                throw ABError(.daemonUnreachable, "lost the connection to the daemon: \(error)", retryable: true)
            }
            switch outcome {
            case .finished(let result):
                return result
            case .staleDaemonStopped:
                replacedStaleDaemon = true
                try await waitUntilStopped()
            }
        }
    }

    private enum Outcome<Result: Sendable>: Sendable {
        case finished(Result)
        case staleDaemonStopped
    }

    private func tryConnect() async -> FrameChannel? {
        try? await FramedChannels.connect(
            group: group, unixDomainSocketPath: configuration.paths.socketPath,
            framing: .ndjson(maxFrameLength: WireLimits.maxFrameLength))
    }

    private enum StartLockOutcome {
        case acquired(FileLock)
        case connected(FrameChannel)
    }

    private func connect(autoStart: Bool) async throws(ABError) -> FrameChannel? {
        if let channel = await tryConnect() { return channel }
        guard autoStart else { return nil }

        let deadline = clock.now + configuration.startTimeout
        try ensureHomeDirectories()

        let startLock: FileLock
        switch try await acquireStartLock(until: deadline) {
        case .connected(let channel):
            return channel
        case .acquired(let lock):
            startLock = lock
        }
        defer { withExtendedLifetime(startLock) {} }

        if let channel = await tryConnect() { return channel }
        let daemon = try spawnDaemon()
        while true {
            if let channel = await tryConnect() { return channel }
            if let status = daemon.exitStatus {
                // Our daemon is gone. A daemon started by someone else may still answer.
                if let channel = await tryConnect() { return channel }
                throw ABError(
                    .daemonUnreachable, "the daemon exited during startup (\(status))",
                    hint: "see \(configuration.paths.daemonLogPath)")
            }
            try await pause(until: deadline)
        }
    }

    private func ensureHomeDirectories() throws(ABError) {
        do {
            try PrivateDirectory.ensure(configuration.paths.home)
            try PrivateDirectory.ensure(configuration.paths.runDirectory)
            try PrivateDirectory.ensure(configuration.paths.logsDirectory)
        } catch {
            throw ABError(.daemonUnreachable, "cannot create \(configuration.paths.home): \(error)")
        }
    }

    /// Only one client starts the daemon; the others wait for its socket.
    private func acquireStartLock(until deadline: ContinuousClock.Instant) async throws(ABError) -> StartLockOutcome {
        while true {
            let startLock: FileLock?
            do {
                startLock = try FileLock.tryAcquire(path: configuration.paths.startLockPath)
            } catch {
                throw ABError(.daemonUnreachable, "cannot take the daemon start lock: \(error.description)")
            }
            if let startLock { return .acquired(startLock) }
            if let channel = await tryConnect() { return .connected(channel) }
            try await pause(until: deadline)
        }
    }

    private func spawnDaemon() throws(ABError) -> ChildProcess {
        do {
            return ChildProcess(
                pid: try ProcessSpawner.spawn(
                    SpawnRequest(
                        executable: configuration.daemonExecutable,
                        arguments: ["daemon"],
                        environment: configuration.environment,
                        outputPath: configuration.paths.daemonLogPath,
                        detachment: .session
                    )))
        } catch {
            throw ABError(
                .daemonUnreachable, "cannot start the daemon: \(error.description)",
                hint: "expected the daemon binary at \(configuration.daemonExecutable)")
        }
    }

    /// Waits until no daemon owns this home any more.
    ///
    /// The daemon holds its instance lock until it has closed every browser and exited,
    /// so being able to take the lock is the proof that it is gone.
    public func waitUntilStopped() async throws(ABError) {
        let deadline = clock.now + configuration.startTimeout
        while true {
            do {
                if try FileLock.tryAcquire(path: configuration.paths.instanceLockPath) != nil { return }
            } catch {
                // No lock file can be opened: no daemon has ever run in this home.
                return
            }
            try await pause(until: deadline)
        }
    }

    private func pause(until deadline: ContinuousClock.Instant) async throws(ABError) {
        guard clock.now < deadline else {
            throw ABError(
                .daemonUnreachable, "the daemon did not become ready in time", retryable: true,
                details: ["log": .string(configuration.paths.daemonLogPath)])
        }
        try? await clock.sleep(for: .milliseconds(20))
    }
}
