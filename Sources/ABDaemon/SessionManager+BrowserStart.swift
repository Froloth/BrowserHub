internal import ABChromium
internal import ABCore
internal import ABProtocol
internal import ABSystem
internal import Foundation

/// Starting a browser and wiring per-session download isolation, shared by `launch` and `relaunch`.
extension SessionManager {
    /// Sends the browser's downloads into the session's downloads directory. On failure the browser is closed.
    func enableDownloads(of browser: ChromiumBrowser, session id: SessionID) async throws(ABError) {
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

    /// Starts a browser for the session on its profile and watches it for an exit.
    func startBrowser(_ id: SessionID, profile: ProfileName?, headless: Bool) async throws(ABError) -> ChromiumBrowser {
        let executable = try BrowserLocator.locate(
            explicitPath: nil, environment: environment, home: paths.home
        ) { path in
            FileManager.default.isExecutableFile(atPath: path)
        }
        let sessionDirectory = paths.sessionDirectory(id)
        if let profile, let retiredHome {
            try ProfileMigration.requireCopied(profile, paths: paths, retiredHome: retiredHome)
        }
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
        // A launched browser always has its process; the guard only satisfies the type.
        guard let process = browser.process else { return browser }
        let pid = process.pid
        // Lets the next daemon find this browser if this daemon dies without closing it.
        if let startToken = ProcessTable.startToken(of: pid) {
            BrowserRecord(pid: pid, startToken: startToken, userDataDirectory: userDataDirectory)
                .write(toSessionDirectory: sessionDirectory)
        }
        Task { [process] in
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
                // A browser started elsewhere has no process of ours: 0 stands for "not known".
                pid: browser.process?.pid ?? 0,
                headless: browser.headless,
                // A connected browser shows what its own launch flags show; only ours is known.
                detectable: browser.isExternal ? nil : BrowserInfo.automationSignals(headless: browser.headless)
            ),
            policy: policy.config.isPermissive ? nil : policy.config
        )
    }
}
