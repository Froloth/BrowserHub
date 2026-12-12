// Value types for the managed Chrome for Testing install: platform names, the manifest published by
// Google, validated install requests, and the record that names the active install.

/// A Chrome for Testing build target, named as in the official manifests.
public enum CFTPlatform: String, Sendable, Equatable, Codable, CaseIterable {
    case macArm64 = "mac-arm64"
    case macX64 = "mac-x64"
    case linux64

    /// The platform of this machine, or nil where Chrome for Testing publishes no build (for example Linux arm64).
    public static var current: Self? {
        #if os(macOS) && arch(arm64)
        .macArm64
        #elseif os(macOS)
        .macX64
        #elseif os(Linux) && arch(x86_64)
        .linux64
        #else
        nil
        #endif
    }

    /// Top-level directory inside the archive, such as `chrome-linux64`.
    public var archiveRoot: String { "chrome-" + rawValue }

    /// The browser binary relative to the directory the archive is extracted into.
    public var executableRelativePath: String {
        switch self {
        case .linux64:
            archiveRoot + "/chrome"
        case .macArm64, .macX64:
            archiveRoot + "/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
        }
    }
}

extension AppPaths {
    /// Managed browsers: one directory per installed version plus `current.json`.
    public var browsersDirectory: String { home + "/browsers" }
    /// Names the active managed browser. Written atomically with mode `0600`.
    public var currentBrowserManifestPath: String { Self.currentBrowserManifestPath(home: home) }

    /// `currentBrowserManifestPath` for a bare home path, for callers that hold no resolved `AppPaths`.
    public static func currentBrowserManifestPath(home: String) -> String { home + "/browsers/current.json" }

    public func managedBrowserDirectory(version: String, platform: CFTPlatform) -> String {
        browsersDirectory + "/" + platform.rawValue + "-" + version
    }
}

/// One downloadable file of a release. `sha256` is not part of the official manifests; mirrors may add it.
public struct CFTDownload: Sendable, Equatable, Codable {
    public var platform: String
    public var url: String
    public var sha256: String?

    public init(platform: String, url: String, sha256: String? = nil) {
        self.platform = platform
        self.url = url
        self.sha256 = sha256
    }
}

/// One Chrome for Testing release and its `chrome` downloads.
public struct CFTRelease: Sendable, Equatable {
    public var version: String
    public var channel: String?
    public var downloads: [CFTDownload]

    public init(version: String, channel: String?, downloads: [CFTDownload]) {
        self.version = version
        self.channel = channel
        self.downloads = downloads
    }

    public func chromeDownload(for platform: CFTPlatform) -> CFTDownload? {
        downloads.first { $0.platform == platform.rawValue }
    }
}

private struct WireManifest: Decodable {
    var channels: [String: WireRelease]?
    var versions: [WireRelease]?
}

private struct WireRelease: Decodable {
    var channel: String?
    var version: String
    var downloads: WireDownloads?
}

private struct WireDownloads: Decodable {
    var chrome: [CFTDownload]?
}

/// Decoded `last-known-good-versions-with-downloads.json` (a `channels` object) or
/// `known-good-versions-with-downloads.json` (a `versions` array).
public struct CFTManifest: Sendable, Equatable {
    public var releases: [CFTRelease]

    public init(releases: [CFTRelease]) {
        self.releases = releases
    }

    public static func decode(_ bytes: [UInt8]) throws(ABError) -> Self {
        let wire: WireManifest
        do {
            wire = try JSONCoding.decode(WireManifest.self, from: bytes)
        } catch {
            throw ABError(.engineError, "the Chrome for Testing manifest is not valid JSON")
        }
        guard wire.channels != nil || wire.versions != nil else {
            throw ABError(.engineError, "the document has neither `channels` nor `versions`; not a CfT manifest")
        }
        let fromChannels = (wire.channels ?? [:]).sorted { $0.key < $1.key }.map { key, release in
            CFTRelease(
                version: release.version, channel: release.channel ?? key, downloads: release.downloads?.chrome ?? [])
        }
        let fromVersions = (wire.versions ?? []).map { release in
            CFTRelease(version: release.version, channel: release.channel, downloads: release.downloads?.chrome ?? [])
        }
        return Self(releases: fromChannels + fromVersions)
    }

    /// The release of a channel such as `Stable`. The match ignores case.
    public func release(channel: String) -> CFTRelease? {
        releases.first { $0.channel?.lowercased() == channel.lowercased() }
    }

    public func release(version: String) -> CFTRelease? {
        releases.first { $0.version == version }
    }
}

/// Checks for values that come from the command line, the environment or a downloaded manifest.
public enum InstallValidation {
    public static let channels = ["Stable", "Beta", "Dev", "Canary"]
    static let loopbackPrefixes = ["http://127.0.0.1", "http://localhost"]

    /// A Chrome version such as `131.0.6778.85`. Digits and dots only, so it is safe inside a path.
    public static func version(_ raw: String) throws(ABError) -> String {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        let wellFormed =
            raw.utf8.count <= 32 && (2...4).contains(parts.count)
            && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (0x30...0x39).contains($0) } }
        guard wellFormed else {
            throw ABError(
                .invalidArguments, "invalid Chrome version \(raw)", hint: "use digits and dots, as in 131.0.6778.85")
        }
        return raw
    }

    public static func channel(_ raw: String) throws(ABError) -> String {
        guard let match = channels.first(where: { $0.lowercased() == raw.lowercased() }) else {
            throw ABError(
                .invalidArguments, "unknown channel \(raw)", hint: "use " + channels.joined(separator: ", "))
        }
        return match
    }

    /// A SHA-256 digest as 64 hexadecimal digits. Returns it in lowercase.
    public static func sha256(_ raw: String) throws(ABError) -> String {
        let lowered = raw.lowercased()
        let isHexDigit: (UInt8) -> Bool = { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        guard lowered.utf8.count == 64, lowered.utf8.allSatisfy(isHexDigit) else {
            throw ABError(.invalidArguments, "invalid SHA-256 digest", hint: "pass 64 hexadecimal digits")
        }
        return lowered
    }

    /// `https` anywhere, or plain `http` to a loopback host (used by tests and local mirrors).
    public static func url(_ raw: String, what: String) throws(ABError) -> String {
        let clean = raw.utf8.count <= 2_048 && raw.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7f }
        let loopback = loopbackPrefixes.contains { prefix in
            guard raw.hasPrefix(prefix) else { return false }
            let next = raw.dropFirst(prefix.count).first
            return next == nil || next == ":" || next == "/"
        }
        guard clean, raw.hasPrefix("https://") || loopback else {
            throw ABError(
                .invalidArguments, "\(what) must be an https URL (http is accepted only for localhost)",
                details: ["what": .string(what)])
        }
        return raw
    }
}

/// A validated `froloth-browser install` request. `version` and `channel` exclude each other; neither means `Stable`.
public struct InstallRequest: Sendable, Equatable {
    public var version: String?
    public var channel: String?
    public var manifestURL: String?
    public var expectedSHA256: String?
    public var platform: CFTPlatform?

    public init(
        version: String? = nil,
        channel: String? = nil,
        manifestURL: String? = nil,
        expectedSHA256: String? = nil,
        platform: CFTPlatform? = nil
    ) throws(ABError) {
        if version != nil && channel != nil {
            throw ABError(.invalidArguments, "pass either --version or --channel, not both")
        }
        self.version = try version.map { raw throws(ABError) in try InstallValidation.version(raw) }
        self.channel = try channel.map { raw throws(ABError) in try InstallValidation.channel(raw) }
        self.manifestURL = try manifestURL.map { raw throws(ABError) in
            try InstallValidation.url(raw, what: "manifest URL")
        }
        self.expectedSHA256 = try expectedSHA256.map { raw throws(ABError) in try InstallValidation.sha256(raw) }
        self.platform = platform
    }
}

/// The active managed browser, stored in `current.json`.
public struct InstalledBrowserRecord: Sendable, Equatable, Codable {
    public var version: String
    public var platform: CFTPlatform
    public var executablePath: String
    public var sha256: String
    public var installedAtEpochSeconds: Int

    public init(
        version: String, platform: CFTPlatform, executablePath: String, sha256: String, installedAtEpochSeconds: Int
    ) {
        self.version = version
        self.platform = platform
        self.executablePath = executablePath
        self.sha256 = sha256
        self.installedAtEpochSeconds = installedAtEpochSeconds
    }

    public static func decode(_ bytes: [UInt8]) throws(ABError) -> Self {
        do {
            return try JSONCoding.decode(Self.self, from: bytes)
        } catch {
            throw ABError(
                .internalError, "the managed browser record is corrupt",
                hint: "run `froloth-browser install --remove`, then `froloth-browser install`")
        }
    }

    public func encoded() throws(ABError) -> [UInt8] {
        do {
            return try JSONCoding.encode(self)
        } catch {
            throw ABError(.internalError, "cannot encode the managed browser record")
        }
    }
}
