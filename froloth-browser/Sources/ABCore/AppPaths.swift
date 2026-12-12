/// Filesystem layout of one froloth-browser installation. Pure: every input is passed in.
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

    public static let homeEnvironmentKey = "FROLOTH_BROWSER_HOME"
    public static let socketEnvironmentKey = "FROLOTH_BROWSER_SOCKET"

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
    /// Held by the daemon for its whole life: guarantees one daemon per home.
    public var instanceLockPath: String { runDirectory + "/daemon.instance.lock" }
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
        let resolvedHome = try resolveHome(environment: environment, userHome: userHome, platform: platform)
        let resolvedSocket: String
        if let override = environment[socketEnvironmentKey], !override.isEmpty {
            guard override.hasPrefix("/") else {
                throw ABError(.invalidArguments, "\(socketEnvironmentKey) must be an absolute path")
            }
            resolvedSocket = override
        } else {
            resolvedSocket = resolvedHome + "/run/daemon.sock"
        }
        guard resolvedSocket.utf8.count <= platform.maxSocketPathLength else {
            throw ABError(
                .invalidArguments,
                "socket path is \(resolvedSocket.utf8.count) bytes; the limit is \(platform.maxSocketPathLength)",
                hint: "set \(socketEnvironmentKey) to a shorter absolute path"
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
            return userHome + "/Library/Application Support/froloth-browser"
        case .linux:
            if let state = environment["XDG_STATE_HOME"], state.hasPrefix("/") {
                return state + "/froloth-browser"
            }
            return userHome + "/.local/state/froloth-browser"
        }
    }
}
