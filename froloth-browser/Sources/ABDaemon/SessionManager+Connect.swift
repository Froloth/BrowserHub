internal import ABChromium
public import ABCore
public import ABProtocol
internal import ABSystem

/// `session connect`: a session whose browser was started elsewhere.
///
/// Such a session has no browser process of its own. Closing it disconnects and leaves the browser
/// running, no `BrowserRecord` is written (the janitor must never signal that browser), it cannot be
/// relaunched, and it is marked crashed when the connection drops.
extension SessionManager {
    /// Decodes the policy of `params`, then attaches.
    public func connect(_ params: SessionConnectParams) async throws(ABError) -> SessionOpenResult {
        try await connect(params.session, endpoint: params.endpoint, policy: try PolicyEngine(params.policy))
    }

    /// Attaches session `id` to the browser at `endpoint`. A running session of that name is an error;
    /// a crashed one is replaced.
    public func connect(
        _ id: SessionID,
        endpoint: String,
        policy: PolicyEngine = .permissive
    ) async throws(ABError) -> SessionOpenResult {
        while let pending = closing[id] {
            await pending.task.value
        }
        guard launching[id] == nil, sessions[id]?.info.state != .running else {
            throw ABError(
                .invalidArguments, "session \(id) is already open",
                hint: "run `froloth-browser session close` first, or connect with another --session",
                details: ["session": .string(id.rawValue)])
        }
        let task = Task { try await self.attachExternal(id, endpoint: endpoint, policy: policy) }
        // Registered as a launch so commands and opens of this session wait for the attach to finish.
        launching[id] = Launch(task: task, profile: nil, policy: policy, headless: true)
        defer { launching[id] = nil }
        do {
            return SessionOpenResult(session: try await task.value, created: true)
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.internalError, "session connect failed: \(error)")
        }
    }

    private func attachExternal(
        _ id: SessionID,
        endpoint: String,
        policy: PolicyEngine
    ) async throws(ABError) -> SessionInfo {
        if let crashed = sessions.removeValue(forKey: id) {
            await retire(crashed)
        }
        do {
            try PrivateDirectory.ensure(paths.sessionDirectory(id))
        } catch {
            throw ABError(.internalError, "cannot create the session directory: \(error)")
        }
        // The browser belongs to the user: its download settings stay as they are, so downloads are not
        // tracked in a connected session.
        let browser = try await ExternalBrowserAttacher.connect(endpoint: endpoint, group: group)
        let info = Self.info(id, profile: nil, policy: policy, browser: browser)
        sessions[id] = Entry(
            info: info, browser: browser, queue: SessionCommandQueue(), lastUsed: clock.now, policy: policy)
        announce(.sessionOpened, session: id, browser: browser)
        Task {
            await browser.waitUntilDisconnected()
            self.externalBrowserDisconnected(id, browser: browser)
        }
        return info
    }

    /// Marks the session crashed when the connection to its external browser drops while the session
    /// still uses that browser. Pids cannot tell external browsers apart, so the browser object does.
    func externalBrowserDisconnected(_ id: SessionID, browser: ChromiumBrowser) {
        guard var entry = sessions[id], entry.browser === browser else { return }
        entry.info.state = .crashed
        sessions[id] = entry
    }
}
