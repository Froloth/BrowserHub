public import ABCore
internal import ABSystem
internal import Foundation

/// A Chromium-family executable chosen for launching.
public struct BrowserExecutable: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable {
        case explicit
        case environment
        /// The Chrome for Testing build installed by `browserctl install`.
        case managed
        case system
    }

    public var path: String
    public var source: Source

    public init(path: String, source: Source) {
        self.path = path
        self.source = source
    }
}

/// Finds the browser binary. The executable probe is passed in; only the managed install record is read from disk.
public enum BrowserLocator {
    public static let environmentKey = "BROWSERHUB_AUTOMATED_CHROME"

    static let macOSCandidates = [
        "/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing",
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"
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

    /// Order: explicit path, then `BROWSERHUB_AUTOMATED_CHROME`, then the managed Chrome for Testing, then system
    /// locations.
    /// An explicit or environment path that is not executable is an error; it does not fall through.
    /// A managed install whose record is missing, corrupt or points at a missing binary is skipped.
    /// `home` overrides the BrowserHub home that holds the managed install; without it the home is resolved
    /// from `environment` and the current user.
    public static func locate(
        explicitPath: String?,
        environment: [String: String],
        platform: AppPaths.Platform = .current,
        home: String? = nil,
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
        let managed = managedExecutable(environment: environment, platform: platform, home: home)
        if let managed, isExecutable(managed) {
            return BrowserExecutable(path: managed, source: .managed)
        }
        for candidate in systemCandidates(platform: platform, environment: environment) where isExecutable(candidate) {
            return BrowserExecutable(path: candidate, source: .system)
        }
        throw ABError(
            .browserNotFound,
            "no Chromium-family browser was found",
            hint: "run `browserctl install`, install Google Chrome, or set \(environmentKey) to a "
                + "Chrome, Chromium or Edge executable"
        )
    }

    /// The binary named by `current.json`, or nil when there is no usable record.
    static func managedExecutable(
        environment: [String: String],
        platform: AppPaths.Platform,
        home: String?
    ) -> String? {
        let manifestPath: String
        if let home {
            manifestPath = AppPaths.currentBrowserManifestPath(home: home)
        } else {
            let resolved = try? AppPaths.resolve(
                environment: environment, userHome: CurrentProcess.userHomeDirectory, platform: platform)
            guard let resolved else { return nil }
            manifestPath = resolved.currentBrowserManifestPath
        }
        guard let data = FileManager.default.contents(atPath: manifestPath),
            let record = try? InstalledBrowserRecord.decode([UInt8](data))
        else {
            return nil
        }
        return record.executablePath
    }
}
