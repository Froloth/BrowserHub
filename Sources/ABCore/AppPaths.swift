/// Filesystem layout of the BrowserHub home that the `browserctl` daemon owns. Pure: every input is
/// passed in.
public struct AppPaths: Sendable, Equatable {
    public enum Platform: Sendable, Equatable {
        case macOS
        case linux

        public static var current: Self {
            #if os(macOS)
            .macOS
            #else
            .linux
            #endif
        }

        /// Largest socket path in bytes that fits `sockaddr_un.sun_path` with its terminating NUL.
        public var maxSocketPathLength: Int {
            switch self {
            case .macOS: 103
            case .linux: 107
            }
        }
    }

    public static let homeEnvironmentKey = "BROWSERHUB_HOME"
    /// Variables of the retired `froloth-browser` and `froloth-browserd`. Setting one is an error that names what
    /// replaced it, so a value is never ignored without notice.
    public static let retiredEnvironment: [(name: String, replacement: String)] = [
        ("FROLOTH_BROWSER_HOME", "set BROWSERHUB_HOME instead"),
        ("FROLOTH_BROWSER_SOCKET", "unset it; the socket is always daemon.sock in BROWSERHUB_HOME"),
        ("FROLOTH_BROWSER_DAEMON_IDLE_SECONDS", "set BROWSERHUB_DAEMON_IDLE_SECONDS instead"),
        ("FROLOTH_BROWSER_SESSION_IDLE_SECONDS", "set BROWSERHUB_SESSION_IDLE_SECONDS instead"),
        // Renamed with the command line in BH-7.4b; no aliases.
        ("FROLOTH_BROWSER_SESSION", "set BROWSERHUB_SESSION instead"),
        ("FROLOTH_BROWSER_CHROME", "set BROWSERHUB_AUTOMATED_CHROME instead"),
        ("FROLOTH_BROWSER_ALLOW_DOMAINS", "set BROWSERHUB_ALLOW_DOMAINS instead"),
        ("FROLOTH_BROWSER_DENY_DOMAINS", "set BROWSERHUB_DENY_DOMAINS instead"),
        ("FROLOTH_BROWSER_NO_EVAL", "set BROWSERHUB_NO_EVAL instead"),
        ("FROLOTH_BROWSER_SEARCH_URL", "set BROWSERHUB_SEARCH_URL instead"),
        ("FROLOTH_BROWSER_CFT_MANIFEST_URL", "set BROWSERHUB_CFT_MANIFEST_URL instead")
    ]

    public var home: String
    public var socketPath: String

    public var runDirectory: String { home + "/run" }
    public var logsDirectory: String { home + "/logs" }
    public var sessionsDirectory: String { home + "/sessions" }
    /// Browser profiles that outlive their sessions.
    public var profilesDirectory: String { home + "/profiles" }
    /// Default output files (such as screenshots) that outlive session close.
    public var artifactsDirectory: String { home + "/artifacts" }
    public var daemonLogPath: String { logsDirectory + "/daemon.log" }
    /// Held by the daemon for its whole life: guarantees one daemon per home. The same file as BrowserKit's
    /// daemon lock.
    public var instanceLockPath: String { home + "/daemon.lock" }
    /// Held by a client only while it starts the daemon: serializes concurrent starters.
    public var startLockPath: String { runDirectory + "/daemon.start.lock" }

    public func sessionDirectory(_ session: SessionID) -> String {
        sessionsDirectory + "/" + session.rawValue
    }

    public func sessionArtifactsDirectory(_ session: SessionID) -> String {
        artifactsDirectory + "/" + session.rawValue
    }

    /// Where the browser of a session saves downloads.
    public func sessionDownloadsDirectory(_ session: SessionID) -> String {
        sessionArtifactsDirectory(session) + "/downloads"
    }

    public func profileDirectory(_ profile: ProfileName) -> String {
        profilesDirectory + "/" + profile.rawValue
    }

    public static func resolve(
        environment: [String: String],
        userHome: String,
        platform: Platform = .current
    ) throws(ABError) -> Self {
        for retired in retiredEnvironment where environment[retired.name]?.isEmpty == false {
            throw ABError(
                .invalidArguments, "\(retired.name) is no longer read: froloth-browser became browserctl",
                hint: retired.replacement)
        }
        let resolvedHome = try resolveHome(environment: environment, userHome: userHome, platform: platform)
        let resolvedSocket = resolvedHome + "/daemon.sock"
        guard resolvedSocket.utf8.count <= platform.maxSocketPathLength else {
            throw ABError(
                .invalidArguments,
                "socket path is \(resolvedSocket.utf8.count) bytes; the limit is \(platform.maxSocketPathLength)",
                hint: "set \(homeEnvironmentKey) to a shorter absolute path"
            )
        }
        return Self(home: resolvedHome, socketPath: resolvedSocket)
    }

    private static func resolveHome(
        environment: [String: String],
        userHome: String,
        platform: Platform
    ) throws(ABError) -> String {
        if let override = environment[homeEnvironmentKey], !override.isEmpty {
            guard override.hasPrefix("/") else {
                throw ABError(.invalidArguments, "\(homeEnvironmentKey) must be an absolute path")
            }
            return override
        }
        switch platform {
        case .macOS:
            return userHome + "/Library/Application Support/BrowserHub"
        case .linux:
            if let state = environment["XDG_STATE_HOME"], state.hasPrefix("/") {
                return state + "/BrowserHub"
            }
            return userHome + "/.local/state/BrowserHub"
        }
    }

    /// Where `froloth-browserd` kept its home before it became the browserctl daemon. Its named profiles are
    /// copied from here once.
    public static func retiredHome(userHome: String, platform: Platform = .current) -> String {
        switch platform {
        case .macOS: userHome + "/Library/Application Support/froloth-browser"
        case .linux: userHome + "/.local/state/froloth-browser"
        }
    }

    /// The retired home whose named profiles the daemon copies, or nil when `BROWSERHUB_HOME` chooses the home:
    /// a home chosen that way (a test, a second setup) must never take the person's profiles and cookies.
    public static func retiredHomeToCopy(
        environment: [String: String], userHome: String, platform: Platform = .current
    ) -> String? {
        if environment[homeEnvironmentKey]?.isEmpty == false { return nil }
        return retiredHome(userHome: userHome, platform: platform)
    }

    /// The lock the retired daemon held for its whole life in `home`.
    public static func retiredInstanceLockPath(home: String) -> String {
        home + "/run/daemon.instance.lock"
    }
}
