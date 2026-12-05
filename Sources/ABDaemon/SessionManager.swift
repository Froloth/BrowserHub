internal import ABChromium
public import ABCore
public import ABProtocol
internal import ABSystem
internal import Foundation
public import NIOPosix

/// Owns every live session. One session owns one browser process and one profile directory.
public actor SessionManager {
    private struct Entry {
        var info: SessionInfo
        var browser: ChromiumBrowser
        var profileDirectory: String
    }

    private let paths: AppPaths
    private let environment: [String: String]
    private let group: MultiThreadedEventLoopGroup

    private var sessions: [SessionID: Entry] = [:]
    /// Launches in flight, so two concurrent opens of one session start one browser.
    private var launching: [SessionID: Task<SessionInfo, any Error>] = [:]

    public init(paths: AppPaths, environment: [String: String], group: MultiThreadedEventLoopGroup) {
        self.paths = paths
        self.environment = environment
        self.group = group
    }

    public var isEmpty: Bool { sessions.isEmpty && launching.isEmpty }

    public func list() -> [SessionInfo] {
        sessions.values.map(\.info).sorted { $0.id.rawValue < $1.id.rawValue }
    }

    /// Returns the running session, or starts a browser for it. A crashed session is started again.
    public func open(_ id: SessionID) async throws(ABError) -> SessionOpenResult {
        if let entry = sessions[id], entry.info.state == .running {
            return SessionOpenResult(session: entry.info, created: false)
        }
        do {
            if let inFlight = launching[id] {
                return SessionOpenResult(session: try await inFlight.value, created: false)
            }
            let task = Task { try await self.launch(id) }
            launching[id] = task
            defer { launching[id] = nil }
            return SessionOpenResult(session: try await task.value, created: true)
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.internalError, "session launch failed: \(error)")
        }
    }

    public func close(_ id: SessionID) async throws(ABError) {
        guard let entry = sessions.removeValue(forKey: id) else {
            throw ABError(
                .sessionNotFound, "no session named \(id)", hint: "run `agent-browser session list`",
                details: ["session": .string(id.rawValue)])
        }
        await dispose(entry)
    }

    public func closeAll() async {
        let entries = Array(sessions.values)
        sessions.removeAll()
        for entry in entries {
            await dispose(entry)
        }
    }

    private func launch(_ id: SessionID) async throws(ABError) -> SessionInfo {
        if let crashed = sessions.removeValue(forKey: id) {
            await dispose(crashed)
        }
        let executable = try BrowserLocator.locate(explicitPath: nil, environment: environment) { path in
            FileManager.default.isExecutableFile(atPath: path)
        }
        let sessionDirectory = paths.sessionDirectory(id)
        let profileDirectory = sessionDirectory + "/profile"
        do {
            try PrivateDirectory.ensure(sessionDirectory)
        } catch {
            throw ABError(.internalError, "cannot create the session directory: \(error)")
        }
        let browser = try await ChromiumLauncher.launch(
            ChromiumLaunchOptions(
                executable: executable,
                userDataDirectory: profileDirectory,
                headless: true,
                logPath: sessionDirectory + "/browser.log",
                environment: environment
            ),
            group: group
        )
        let info = SessionInfo(
            id: id,
            state: .running,
            browser: BrowserInfo(
                product: browser.version.product,
                protocolVersion: browser.version.protocolVersion,
                pid: browser.process.pid,
                headless: browser.headless
            )
        )
        sessions[id] = Entry(info: info, browser: browser, profileDirectory: profileDirectory)
        let pid = browser.process.pid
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

    private func dispose(_ entry: Entry) async {
        await entry.browser.close()
        // Sessions are ephemeral for now: the profile does not outlive the session.
        try? FileManager.default.removeItem(atPath: paths.sessionDirectory(entry.info.id))
    }
}
