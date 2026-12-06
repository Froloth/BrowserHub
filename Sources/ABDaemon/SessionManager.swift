internal import ABChromium
public import ABCore
public import ABProtocol
internal import ABSystem
internal import Foundation
public import NIOPosix
internal import Synchronization

/// Serializes page commands per session on one consumer task so actor re-entrancy never interleaves
/// concurrent actions. An already-dequeued command keeps running until it completes or the session closes.
final class SessionCommandQueue: Sendable {
    private struct PendingJob: Sendable {
        var run: @Sendable () async -> Void
        var cancel: @Sendable () -> Void
    }

    private struct State: Sendable {
        var accepting = true
        var cancelled = false
        var pending: [PendingJob] = []
        var waiter: CheckedContinuation<Void, Never>?
        var consumer: Task<Void, Never>?
    }

    private let state = Mutex(State())

    init() {
        let consumer = Task { [weak self] in
            while let job = await self?.nextJob() {
                await job.run()
            }
        }
        state.withLock { $0.consumer = consumer }
    }

    private func nextJob() async -> PendingJob? {
        while true {
            let next: PendingJob? = state.withLock { state in
                if state.cancelled { return nil }
                if !state.pending.isEmpty {
                    return state.pending.removeFirst()
                }
                return nil
            }
            if let next {
                return next
            }
            let shouldExit = state.withLock { $0.cancelled || (!$0.accepting && $0.pending.isEmpty) }
            if shouldExit { return nil }
            await withCheckedContinuation { continuation in
                let wakeNow = state.withLock { state -> Bool in
                    if state.cancelled || !state.pending.isEmpty || (!state.accepting && state.pending.isEmpty) {
                        return true
                    }
                    state.waiter = continuation
                    return false
                }
                if wakeNow {
                    continuation.resume()
                }
            }
        }
    }

    func enqueue<T: Sendable>(
        _ work: @escaping @Sendable () async throws(ABError) -> T
    ) async throws(ABError) -> T {
        let outcome: Result<T, ABError> = await withCheckedContinuation { resume in
            let job = PendingJob(
                run: {
                    let result: Result<T, ABError>
                    do {
                        result = .success(try await work())
                    } catch let error as ABError {
                        result = .failure(error)
                    } catch {
                        result = .failure(ABError(.internalError, "\(error)"))
                    }
                    resume.resume(returning: result)
                },
                cancel: {
                    resume.resume(
                        returning: .failure(
                            ABError(.sessionNotFound, "the session is closing", hint: "open the session again")))
                }
            )
            let queued = state.withLock { state -> Bool in
                guard state.accepting, !state.cancelled else { return false }
                state.pending.append(job)
                state.waiter?.resume()
                state.waiter = nil
                return true
            }
            if !queued {
                job.cancel()
            }
        }
        switch outcome {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }

    func finish() async {
        let consumer = state.withLock { state -> Task<Void, Never>? in
            state.accepting = false
            state.waiter?.resume()
            state.waiter = nil
            return state.consumer
        }
        await consumer?.value
    }

    func cancel() {
        let (dropped, consumer) = state.withLock { state -> ([PendingJob], Task<Void, Never>?) in
            state.accepting = false
            state.cancelled = true
            let dropped = state.pending
            state.pending.removeAll()
            state.waiter?.resume()
            state.waiter = nil
            return (dropped, state.consumer)
        }
        consumer?.cancel()
        for job in dropped {
            job.cancel()
        }
    }
}

/// Owns every live session. One session owns one browser process and one profile directory.
public actor SessionManager {
    private struct Entry {
        var info: SessionInfo
        var browser: ChromiumBrowser
        var queue: SessionCommandQueue
        var lastUsed: ContinuousClock.Instant
    }

    private struct Launch {
        var task: Task<SessionInfo, any Error>
        var profile: ProfileName?
    }

    private struct Closing {
        var task: Task<Void, Never>
        var profile: ProfileName?
    }

    private let paths: AppPaths
    private let environment: [String: String]
    private let group: MultiThreadedEventLoopGroup
    private let clock = ContinuousClock()

    private var sessions: [SessionID: Entry] = [:]
    /// Launches in flight, so two concurrent opens of one session start one browser.
    private var launching: [SessionID: Launch] = [:]
    /// Sessions whose browser is shutting down. Their name and profile are not free until that ends.
    private var closing: [SessionID: Closing] = [:]

    public init(paths: AppPaths, environment: [String: String], group: MultiThreadedEventLoopGroup) {
        self.paths = paths
        self.environment = environment
        self.group = group
    }

    public var isEmpty: Bool { sessions.isEmpty && launching.isEmpty && closing.isEmpty }

    public func list() -> [SessionInfo] {
        sessions.values.map(\.info).sorted { $0.id.rawValue < $1.id.rawValue }
    }

    /// Returns the running session, or starts a browser for it. A crashed session is started again.
    ///
    /// Without `profile` the session gets a profile that is deleted when it closes; an existing session
    /// is reused whatever its profile. With `profile` the session uses that named profile, which only
    /// one session can use at a time.
    public func open(_ id: SessionID, profile: ProfileName? = nil) async throws(ABError) -> SessionOpenResult {
        // A browser that is shutting down still owns its session directory and its profile.
        while let pending = closing[id] ?? closing.values.first(where: { profile != nil && $0.profile == profile }) {
            await pending.task.value
        }
        if let entry = sessions[id] {
            try Self.checkProfile(requested: profile, current: entry.info.profile, session: id)
            if entry.info.state == .running {
                sessions[id]?.lastUsed = clock.now
                return SessionOpenResult(session: entry.info, created: false)
            }
        }
        do {
            if let inFlight = launching[id] {
                try Self.checkProfile(requested: profile, current: inFlight.profile, session: id)
                return SessionOpenResult(session: try await inFlight.task.value, created: false)
            }
            let profile = profile ?? sessions[id]?.info.profile
            if let profile, let holder = holder(of: profile, except: id) {
                throw ABError(
                    .profileInUse, "profile \(profile) is in use by session \(holder)",
                    hint: "close that session, or open this one with another profile",
                    details: ["profile": .string(profile.rawValue), "session": .string(holder.rawValue)])
            }
            let task = Task { try await self.launch(id, profile: profile) }
            launching[id] = Launch(task: task, profile: profile)
            defer { launching[id] = nil }
            return SessionOpenResult(session: try await task.value, created: true)
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.internalError, "session launch failed: \(error)")
        }
    }

    /// Runs a page command serialized inside the session's FIFO command queue.
    func withPage<T: Sendable>(
        of id: SessionID,
        autoOpen: Bool = false,
        timeout: Duration = .seconds(30),
        _ body: @escaping @Sendable (ChromiumBrowser, String) async throws(ABError) -> T
    ) async throws(ABError) -> T {
        while let pending = closing[id] {
            await pending.task.value
        }
        if sessions[id] == nil {
            if let inFlight = launching[id] {
                do {
                    _ = try await inFlight.task.value
                } catch let error as ABError {
                    throw error
                } catch {
                    throw ABError(.internalError, "session launch failed: \(error)")
                }
            } else if autoOpen {
                _ = try await open(id, profile: nil)
            }
        }
        guard let entry = sessions[id] else {
            throw ABError(
                .sessionNotFound,
                "no session named \(id)",
                hint: "run `agent-browser open <url>` or `agent-browser session open`",
                details: ["session": .string(id.rawValue)]
            )
        }
        guard entry.info.state != .crashed else {
            throw ABError(
                .browserCrashed,
                "the browser of session \(id) has crashed",
                hint: "run `agent-browser session open` to start a new browser",
                details: ["session": .string(id.rawValue)]
            )
        }
        sessions[id]?.lastUsed = clock.now
        let directory = paths.sessionDirectory(id)
        defer {
            if sessions[id] != nil {
                sessions[id]?.lastUsed = clock.now
            }
        }
        let clock = self.clock
        return try await entry.queue.enqueue { () async throws(ABError) -> T in
            do {
                return try await withDeadline(timeout + .seconds(2), clock: clock, what: "page command") {
                    try await body(entry.browser, directory)
                }
            } catch let error as ABError {
                throw error
            } catch {
                throw ABError(.internalError, "page command failed: \(error)")
            }
        }
    }

    public func close(_ id: SessionID) async throws(ABError) {
        guard let entry = sessions.removeValue(forKey: id) else {
            throw ABError(
                .sessionNotFound, "no session named \(id)", hint: "run `agent-browser session list`",
                details: ["session": .string(id.rawValue)])
        }
        await retire(entry)
    }

    public func closeAll() async {
        let entries = Array(sessions.values)
        sessions.removeAll()
        for entry in entries {
            await retire(entry)
        }
    }

    /// Closes every session that was not used for `limit`. Returns the sessions it closed.
    public func closeIdle(after limit: Duration, now: ContinuousClock.Instant) async -> [SessionID] {
        let idle = sessions.values.filter { now - $0.lastUsed >= limit }.sorted { $0.info.id.rawValue < $1.info.id.rawValue }
        for entry in idle {
            sessions[entry.info.id] = nil
        }
        for entry in idle {
            await retire(entry)
        }
        return idle.map(\.info.id)
    }

    private static func checkProfile(requested: ProfileName?, current: ProfileName?, session: SessionID) throws(ABError) {
        guard let requested, requested != current else { return }
        throw ABError(
            .invalidArguments,
            "session \(session) is open with \(current.map { "profile \($0)" } ?? "a temporary profile")",
            hint: "close the session first, or leave out the profile to reuse it",
            details: ["session": .string(session.rawValue)])
    }

    private func holder(of profile: ProfileName, except id: SessionID) -> SessionID? {
        let live = sessions.values.first { $0.info.profile == profile && $0.info.id != id }?.info.id
        return live ?? launching.first { $0.value.profile == profile && $0.key != id }?.key
    }

    private func launch(_ id: SessionID, profile: ProfileName?) async throws(ABError) -> SessionInfo {
        if let crashed = sessions.removeValue(forKey: id) {
            await retire(crashed)
        }
        let executable = try BrowserLocator.locate(explicitPath: nil, environment: environment) { path in
            FileManager.default.isExecutableFile(atPath: path)
        }
        let sessionDirectory = paths.sessionDirectory(id)
        let userDataDirectory = profile.map { paths.profileDirectory($0) } ?? sessionDirectory + "/profile"
        do {
            try PrivateDirectory.ensure(sessionDirectory)
            try PrivateDirectory.ensure(userDataDirectory)
        } catch {
            throw ABError(.internalError, "cannot create the session directories: \(error)")
        }
        let browser = try await ChromiumLauncher.launch(
            ChromiumLaunchOptions(
                executable: executable,
                userDataDirectory: userDataDirectory,
                headless: true,
                logPath: sessionDirectory + "/browser.log",
                environment: environment
            ),
            group: group
        )
        let pid = browser.process.pid
        // Lets the next daemon find this browser if this daemon dies without closing it.
        if let startToken = ProcessTable.startToken(of: pid) {
            BrowserRecord(pid: pid, startToken: startToken, userDataDirectory: userDataDirectory)
                .write(toSessionDirectory: sessionDirectory)
        }
        let info = SessionInfo(
            id: id,
            state: .running,
            profile: profile,
            browser: BrowserInfo(
                product: browser.version.product,
                protocolVersion: browser.version.protocolVersion,
                pid: pid,
                headless: browser.headless
            )
        )
        sessions[id] = Entry(info: info, browser: browser, queue: SessionCommandQueue(), lastUsed: clock.now)
        Task { [process = browser.process] in
            guard (try? await process.waitForExit()) != nil else { return }
            self.browserExited(id, pid: pid)
        }
        return info
    }

    /// Marks the session crashed when its browser exits while the session is still registered.
    private func browserExited(_ id: SessionID, pid: Int32) {
        guard var entry = sessions[id], entry.info.browser.pid == pid else { return }
        entry.info.state = .crashed
        sessions[id] = entry
    }

    /// Shuts down the browser of a session that was already taken out of `sessions`. The session
    /// directory goes with it; a named profile stays.
    private func retire(_ entry: Entry) async {
        let id = entry.info.id
        let directory = paths.sessionDirectory(id)
        let clock = self.clock
        let task = Task {
            do {
                try await withDeadline(.seconds(2), clock: clock, what: "session queue drain") {
                    await entry.queue.finish()
                }
            } catch {
                entry.queue.cancel()
            }
            await entry.browser.close()
            await entry.queue.finish()
            try? FileManager.default.removeItem(atPath: directory)
        }
        closing[id] = Closing(task: task, profile: entry.info.profile)
        await task.value
        closing[id] = nil
    }
}
