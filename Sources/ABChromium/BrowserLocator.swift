public import ABCore

/// A Chromium-family executable chosen for launching.
public struct BrowserExecutable: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable {
        case explicit
        case environment
        case system
    }

    public var path: String
    public var source: Source

    public init(path: String, source: Source) {
        self.path = path
        self.source = source
    }
}

/// Finds the browser binary. Pure: the filesystem probe is passed in.
public enum BrowserLocator {
    public static let environmentKey = "AGENT_BROWSER_CHROME"

    static let macOSCandidates = [
        "/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing",
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    ]

    static let linuxCommandNames = ["google-chrome", "google-chrome-stable", "chromium", "chromium-browser"]

    /// Paths probed when neither an explicit path nor the environment variable is given.
    public static func systemCandidates(platform: AppPaths.Platform, environment: [String: String]) -> [String] {
        switch platform {
        case .macOS:
            return macOSCandidates
        case .linux:
            let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            return linuxCommandNames.flatMap { name in directories.map { "\($0)/\(name)" } }
        }
    }

    /// Order: explicit path, then `AGENT_BROWSER_CHROME`, then system locations.
    /// An explicit or environment path that is not executable is an error; it does not fall through.
    public static func locate(
        explicitPath: String?,
        environment: [String: String],
        platform: AppPaths.Platform = .current,
        isExecutable: (String) -> Bool
    ) throws(ABError) -> BrowserExecutable {
        if let explicitPath {
            guard isExecutable(explicitPath) else {
                throw ABError(.browserNotFound, "browser path is not executable: \(explicitPath)")
            }
            return BrowserExecutable(path: explicitPath, source: .explicit)
        }
        if let fromEnvironment = environment[environmentKey], !fromEnvironment.isEmpty {
            guard isExecutable(fromEnvironment) else {
                throw ABError(.browserNotFound, "\(environmentKey) is not executable: \(fromEnvironment)")
            }
            return BrowserExecutable(path: fromEnvironment, source: .environment)
        }
        for candidate in systemCandidates(platform: platform, environment: environment) where isExecutable(candidate) {
            return BrowserExecutable(path: candidate, source: .system)
        }
        throw ABError(
            .browserNotFound,
            "no Chromium-family browser was found",
            hint: "install Google Chrome or set \(environmentKey) to a Chrome, Chromium or Edge executable"
        )
    }
}
