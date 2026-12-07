internal import ABChromium
public import ABCore
public import ABProtocol
internal import ABSystem
internal import Foundation
public import NIOPosix

/// Owns every live session. One session owns one browser process and one profile directory.
public actor SessionManager {
    struct Entry {
        var info: SessionInfo
        var browser: ChromiumBrowser
        var queue: SessionCommandQueue
        var lastUsed: ContinuousClock.Instant
        var policy: PolicyEngine
    }

    struct Launch {
        var task: Task<SessionInfo, any Error>
        var profile: ProfileName?
        var policy: PolicyEngine
        var headless: Bool
    }

    struct Closing {
        var task: Task<Void, Never>
        var profile: ProfileName?
    }

    let paths: AppPaths
    let environment: [String: String]
    let group: MultiThreadedEventLoopGroup
    let clock = ContinuousClock()

    var sessions: [SessionID: Entry] = [:]
    /// Launches in flight, so two concurrent opens of one session start one browser.
    var launching: [SessionID: Launch] = [:]
    /// Sessions whose browser is shutting down. Their name and profile are not free until that ends.
    var closing: [SessionID: Closing] = [:]
    /// Sessions whose browser `relaunch` is replacing; the exit of the old browser is not a crash.
    var relaunching: Set<SessionID> = []
    /// The event log of every session opened since the daemon started; see `SessionManager+Events`.
    var eventHubs: [SessionID: SessionEventHub] = [:]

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
    ///
    /// A policy other than the permissive one applies to a new session; reusing a session with a different
    /// policy is an error. So is reusing a session in the other browser mode (`headless`; nil means either
    /// for a running session and headless for a new one).
    public func open(
        _ id: SessionID,
        profile: ProfileName? = nil,
        policy: PolicyEngine? = nil,
        headless: Bool? = nil
    ) async throws(ABError) -> SessionOpenResult {
        // A browser that is shutting down still owns its session directory and its profile.
        while let pending = closing[id] ?? closing.values.first(where: { profile != nil && $0.profile == profile }) {
            await pending.task.value
        }
        if let entry = sessions[id] {
            try Self.checkProfile(requested: profile, current: entry.info.profile, session: id)
            try Self.checkPolicy(requested: policy, current: entry.policy, session: id)
            if entry.info.state == .running {
                try Self.checkMode(requested: headless, current: entry.info.browser.headless, session: id)
                sessions[id]?.lastUsed = clock.now
                return SessionOpenResult(session: entry.info, created: false)
            }
        }
        do {
            if let inFlight = launching[id] {
                try Self.checkProfile(requested: profile, current: inFlight.profile, session: id)
                try Self.checkPolicy(requested: policy, current: inFlight.policy, session: id)
                try Self.checkMode(requested: headless, current: inFlight.headless, session: id)
                return SessionOpenResult(session: try await inFlight.task.value, created: false)
            }
            let effectiveProfile = profile ?? sessions[id]?.info.profile
            if let effectiveProfile, let holder = holder(of: effectiveProfile, except: id) {
                throw ABError(
                    .profileInUse, "profile \(effectiveProfile) is in use by session \(holder)",
                    hint: "close that session, or open this one with another profile",
                    details: ["profile": .string(effectiveProfile.rawValue), "session": .string(holder.rawValue)])
            }
            let effectivePolicy = policy ?? sessions[id]?.policy ?? .permissive
            let mode = headless ?? sessions[id]?.info.browser.headless ?? true
            let task = Task {
                try await self.launch(id, profile: effectiveProfile, policy: effectivePolicy, headless: mode)
            }
            launching[id] = Launch(task: task, profile: effectiveProfile, policy: effectivePolicy, headless: mode)
            defer { launching[id] = nil }
            return SessionOpenResult(session: try await task.value, created: true)
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.internalError, "session launch failed: \(error)")
        }
    }

    /// The policy of a live or starting session; the permissive policy when there is no such session.
    func policy(of id: SessionID) -> PolicyEngine {
        sessions[id]?.policy ?? launching[id]?.policy ?? .permissive
    }

    /// Runs a page command serialized inside the session's FIFO command queue.
    func withPage<T: Sendable>(
        of id: SessionID,
        autoOpen: Bool = false,
        timeout: Duration = .seconds(30),
        _ body: @escaping @Sendable (ChromiumBrowser, String) async throws(ABError) -> T
    ) async throws(ABError) -> T {
        let entry = try await runningEntry(id, autoOpen: autoOpen)
        sessions[id]?.lastUsed = clock.now
        let directory = paths.sessionDirectory(id)
        defer {
            if sessions[id] != nil {
                sessions[id]?.lastUsed = clock.now
            }
        }
        let commandClock = clock
        return try await entry.queue.enqueue { () async throws(ABError) -> T in
            // A relaunch replaces the browser while later commands wait in the queue.
            let browser = await self.sessions[id]?.browser ?? entry.browser
            do {
                return try await withDeadline(timeout + .seconds(2), clock: commandClock, what: "page command") {
                    try await body(browser, directory)
                }
            } catch let error as ABError {
                throw error
            } catch {
                throw ABError(.internalError, "page command failed: \(error)")
            }
        }
    }

    /// Waits for a closing or launching browser of the session, opens it when asked, and returns the
    /// session's entry once it is running.
    func runningEntry(_ id: SessionID, autoOpen: Bool) async throws(ABError) -> Entry {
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
        return entry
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
        let idle = sessions.values
            .filter { now - $0.lastUsed >= limit }
            .sorted { $0.info.id.rawValue < $1.info.id.rawValue }
        for entry in idle {
            sessions[entry.info.id] = nil
        }
        for entry in idle {
            await retire(entry)
        }
        return idle.map(\.info.id)
    }

    private func launch(
        _ id: SessionID,
        profile: ProfileName?,
        policy: PolicyEngine,
        headless: Bool
    ) async throws(ABError) -> SessionInfo {
        if let crashed = sessions.removeValue(forKey: id) {
            await retire(crashed)
        }
        let browser = try await startBrowser(id, profile: profile, headless: headless)
        let info = Self.info(id, profile: profile, policy: policy, browser: browser)
        sessions[id] = Entry(
            info: info, browser: browser, queue: SessionCommandQueue(), lastUsed: clock.now, policy: policy)
        announce(.sessionOpened, session: id, browser: browser)
        writeJournal(id, tabs: [])
        return info
    }

    /// Marks the session crashed when its browser exits while the session is still registered.
    private func browserExited(_ id: SessionID, pid: Int32) {
        guard !relaunching.contains(id), var entry = sessions[id], entry.info.browser.pid == pid else { return }
        entry.info.state = .crashed
        sessions[id] = entry
    }

    /// Shuts down the browser of a session that was already taken out of `sessions`. The session
    /// directory goes with it, except the journal of a session with a named profile; the profile stays.
    private func retire(_ entry: Entry) async {
        let id = entry.info.id
        let directory = paths.sessionDirectory(id)
        eventHubs[id]?.post(SessionEvent(.sessionClosed, session: id))
        let drainClock = clock
        let task = Task {
            do {
                try await withDeadline(.seconds(2), clock: drainClock, what: "session queue drain") {
                    await entry.queue.finish()
                }
            } catch {
                entry.queue.cancel()
            }
            await entry.browser.close()
            await entry.queue.finish()
            JournalStore.clearSessionDirectory(directory, keepingJournal: entry.info.profile != nil)
        }
        closing[id] = Closing(task: task, profile: entry.info.profile)
        await task.value
        closing[id] = nil
    }
}

/// Rules for reusing a session and its profile.
extension SessionManager {
    private static func checkProfile(
        requested: ProfileName?,
        current: ProfileName?,
        session: SessionID
    ) throws(ABError) {
        guard let requested, requested != current else { return }
        throw ABError(
            .invalidArguments,
            "session \(session) is open with \(current.map { "profile \($0)" } ?? "a temporary profile")",
            hint: "close the session first, or leave out the profile to reuse it",
            details: ["session": .string(session.rawValue)])
    }

    private static func checkPolicy(
        requested: PolicyEngine?,
        current: PolicyEngine,
        session: SessionID
    ) throws(ABError) {
        guard let requested, !requested.config.isPermissive, requested != current else { return }
        throw ABError(
            .invalidArguments, "session \(session) is open with a different policy",
            hint: "close the session first, or open it without policy options to reuse it",
            details: ["session": .string(session.rawValue)])
    }

    private static func checkMode(requested: Bool?, current: Bool, session: SessionID) throws(ABError) {
        guard let requested, requested != current else { return }
        throw ABError(
            .invalidArguments, "session \(session) is running \(current ? "headless" : "headed")",
            hint: "run `agent-browser session relaunch --\(requested ? "headless" : "headed")` to switch modes",
            details: ["session": .string(session.rawValue)])
    }

    private func holder(of profile: ProfileName, except id: SessionID) -> SessionID? {
        let live = sessions.values.first { $0.info.profile == profile && $0.info.id != id }?.info.id
        return live ?? launching.first { $0.value.profile == profile && $0.key != id }?.key
    }

    /// Sends the browser's downloads into the session's downloads directory. On failure the browser is closed.
    private func enableDownloads(of browser: ChromiumBrowser, session id: SessionID) async throws(ABError) {
        let directory = paths.sessionDownloadsDirectory(id)
        do {
            try PrivateDirectory.ensure(directory)
        } catch {
            await browser.close(gracePeriod: .seconds(1))
            throw ABError(.internalError, "cannot create the downloads directory: \(error)")
        }
        do throws(ABError) {
            try await browser.tabs.enableDownloads(into: directory)
        } catch {
            await browser.close(gracePeriod: .seconds(1))
            throw error
        }
    }
}

/// Starting a browser, for `launch` and `relaunch`.
extension SessionManager {
    /// Starts a browser for the session on its profile and watches it for an exit.
    func startBrowser(_ id: SessionID, profile: ProfileName?, headless: Bool) async throws(ABError) -> ChromiumBrowser {
        let executable = try BrowserLocator.locate(
            explicitPath: nil, environment: environment, home: paths.home
        ) { path in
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
                headless: headless,
                logPath: sessionDirectory + "/browser.log",
                environment: environment
            ),
            group: group
        )
        try await enableDownloads(of: browser, session: id)
        let pid = browser.process.pid
        // Lets the next daemon find this browser if this daemon dies without closing it.
        if let startToken = ProcessTable.startToken(of: pid) {
            BrowserRecord(pid: pid, startToken: startToken, userDataDirectory: userDataDirectory)
                .write(toSessionDirectory: sessionDirectory)
        }
        Task { [process = browser.process] in
            guard (try? await process.waitForExit()) != nil else { return }
            self.browserExited(id, pid: pid)
        }
        return browser
    }

    static func info(
        _ id: SessionID, profile: ProfileName?, policy: PolicyEngine, browser: ChromiumBrowser
    ) -> SessionInfo {
        SessionInfo(
            id: id,
            state: .running,
            profile: profile,
            browser: BrowserInfo(
                product: browser.version.product,
                protocolVersion: browser.version.protocolVersion,
                pid: browser.process.pid,
                headless: browser.headless
            ),
            policy: policy.config.isPermissive ? nil : policy.config
        )
    }
}
