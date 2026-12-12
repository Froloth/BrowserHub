public import ABCore
internal import ABSystem
internal import Foundation

/// What `install` did.
public struct InstallOutcome: Sendable, Equatable, Codable {
    public var record: InstalledBrowserRecord
    /// True when the archive digest was compared with an expected value (from the caller or the manifest).
    public var verified: Bool
    /// True when the requested version was already installed and nothing was downloaded.
    public var reused: Bool

    public init(record: InstalledBrowserRecord, verified: Bool, reused: Bool) {
        self.record = record
        self.verified = verified
        self.reused = reused
    }
}

public struct InstallStatus: Sendable, Equatable, Codable {
    public var installed: Bool
    public var record: InstalledBrowserRecord?
    /// False when the record names a binary that is gone or not executable.
    public var executable: Bool

    public init(installed: Bool, record: InstalledBrowserRecord?, executable: Bool) {
        self.installed = installed
        self.record = record
        self.executable = executable
    }
}

public struct RemoveOutcome: Sendable, Equatable, Codable {
    public var removed: Bool
    public var version: String?

    public init(removed: Bool, version: String?) {
        self.removed = removed
        self.version = version
    }
}

/// Downloads, verifies and activates a Chrome for Testing build under `<home>/browsers`.
///
/// Network and archive work goes through `curl` and `unzip`, so no TLS or zip code is linked and the
/// behaviour is the same on macOS and Linux. Staging happens inside the browsers directory (same filesystem,
/// so the final move is a rename) and is removed on success and on failure.
public struct BrowserInstaller: Sendable {
    public static let manifestEnvironmentKey = "FROLOTH_BROWSER_CFT_MANIFEST_URL"
    public static let lastKnownGoodURL =
        "https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json"
    public static let knownGoodURL =
        "https://googlechromelabs.github.io/chrome-for-testing/known-good-versions-with-downloads.json"

    private static let forwardedEnvironment: Set<String> = [
        "PATH", "HOME", "TMPDIR", "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE"
    ]
    private static let toolDirectories = ["/usr/bin", "/bin", "/usr/local/bin", "/opt/homebrew/bin"]

    public var paths: AppPaths
    public var environment: [String: String]

    public init(paths: AppPaths, environment: [String: String]) {
        self.paths = paths
        self.environment = environment
    }

    // MARK: Public operations

    public func install(_ request: InstallRequest) async throws(ABError) -> InstallOutcome {
        guard let platform = request.platform ?? CFTPlatform.current else {
            throw ABError(
                .invalidArguments, "Chrome for Testing has no build for this platform",
                hint: "install a system Chromium and set FROLOTH_BROWSER_CHROME")
        }
        let staging = paths.browsersDirectory + "/.staging-" + UUID().uuidString.prefix(8).lowercased()
        do {
            // Each level is created private; the intermediate directories that `ensure` makes are not.
            for directory in [paths.home, paths.browsersDirectory, staging] {
                try PrivateDirectory.ensure(directory)
            }
        } catch {
            throw ABError(.engineError, "cannot create \(staging): \(error)")
        }
        defer { try? FileManager.default.removeItem(atPath: staging) }

        let (release, download) = try await resolve(request, platform: platform, staging: staging)
        let existing = try readRecord()
        if let existing, isReusable(existing, release: release, request: request, platform: platform) {
            return InstallOutcome(record: existing, verified: false, reused: true)
        }
        let archive = staging + "/archive.zip"
        try await fetch(download.url, to: archive, staging: staging, maxSeconds: 1_800)
        let digest = try Self.digest(ofFileAt: archive)
        let expected = request.expectedSHA256 ?? download.sha256.flatMap { try? InstallValidation.sha256($0) }
        if let expected, expected != digest {
            throw ABError(
                .engineError, "the downloaded archive does not match the expected SHA-256",
                hint: "do not use this file; retry, or check the --sha256 value",
                details: ["expected": .string(expected), "actual": .string(digest)])
        }
        let extracted = staging + "/extracted"
        try await run("unzip", ["-q", archive, "-d", extracted], staging: staging)
        let record = try activate(extracted: extracted, release: release, platform: platform, digest: digest)
        return InstallOutcome(record: record, verified: expected != nil, reused: false)
    }

    /// An install of the same version whose binary is still there, unless the caller expects a different archive.
    private func isReusable(
        _ existing: InstalledBrowserRecord, release: CFTRelease, request: InstallRequest, platform: CFTPlatform
    ) -> Bool {
        existing.version == release.version && existing.platform == platform
            && (request.expectedSHA256 ?? existing.sha256) == existing.sha256
            && FileManager.default.isExecutableFile(atPath: existing.executablePath)
    }

    public func status() throws(ABError) -> InstallStatus {
        guard let record = try readRecord() else {
            return InstallStatus(installed: false, record: nil, executable: false)
        }
        let usable = FileManager.default.isExecutableFile(atPath: record.executablePath)
        return InstallStatus(installed: true, record: record, executable: usable)
    }

    /// Deletes every managed browser and the record. Nothing outside `<home>/browsers` is touched.
    public func remove() throws(ABError) -> RemoveOutcome {
        let version = (try? readRecord())?.version
        guard FileManager.default.fileExists(atPath: paths.browsersDirectory) else {
            return RemoveOutcome(removed: false, version: nil)
        }
        do {
            try FileManager.default.removeItem(atPath: paths.browsersDirectory)
        } catch {
            throw ABError(.engineError, "cannot remove \(paths.browsersDirectory): \(error)")
        }
        return RemoveOutcome(removed: true, version: version)
    }

    // MARK: Manifest

    private func resolve(
        _ request: InstallRequest, platform: CFTPlatform, staging: String
    ) async throws(ABError) -> (CFTRelease, CFTDownload) {
        let configured = request.manifestURL ?? environment[Self.manifestEnvironmentKey]
        let override = try configured.map { raw throws(ABError) in
            try InstallValidation.url(raw, what: "manifest URL")
        }
        var manifest = try await loadManifest(override ?? Self.lastKnownGoodURL, staging: staging)
        var found = lookup(request, in: manifest)
        if found == nil, override == nil, request.version != nil {
            manifest = try await loadManifest(Self.knownGoodURL, staging: staging)
            found = lookup(request, in: manifest)
        }
        guard let release = found else {
            let wanted = request.version ?? request.channel ?? "Stable"
            throw ABError(.engineError, "the manifest has no Chrome for Testing release \(wanted)")
        }
        guard let download = release.chromeDownload(for: platform) else {
            throw ABError(
                .engineError, "Chrome for Testing \(release.version) has no chrome download for \(platform.rawValue)")
        }
        _ = try InstallValidation.version(release.version)
        _ = try InstallValidation.url(download.url, what: "download URL")
        return (release, download)
    }

    private func lookup(_ request: InstallRequest, in manifest: CFTManifest) -> CFTRelease? {
        if let version = request.version { return manifest.release(version: version) }
        return manifest.release(channel: request.channel ?? "Stable")
    }

    private func loadManifest(_ url: String, staging: String) async throws(ABError) -> CFTManifest {
        let file = staging + "/manifest-\(UUID().uuidString.prefix(8)).json"
        try await fetch(url, to: file, staging: staging, maxSeconds: 60)
        guard let data = FileManager.default.contents(atPath: file) else {
            throw ABError(.engineError, "cannot read the downloaded manifest")
        }
        return try CFTManifest.decode([UInt8](data))
    }

    // MARK: Activation

    /// Moves the extracted tree to its final directory and switches `current.json` to it.
    /// On failure nothing of the new install is left behind.
    private func activate(
        extracted: String, release: CFTRelease, platform: CFTPlatform, digest: String
    ) throws(ABError) -> InstalledBrowserRecord {
        let files = FileManager.default
        let final = paths.managedBrowserDirectory(version: release.version, platform: platform)
        let executable = final + "/" + platform.executableRelativePath
        guard files.fileExists(atPath: extracted + "/" + platform.executableRelativePath) else {
            throw ABError(
                .engineError, "the archive does not contain \(platform.executableRelativePath)",
                hint: "check the manifest URL; the archive must be a Chrome for Testing `chrome` download")
        }
        do {
            try? files.removeItem(atPath: final)
            try files.moveItem(atPath: extracted, toPath: final)
            if !files.isExecutableFile(atPath: executable) {
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable)
            }
            let record = InstalledBrowserRecord(
                version: release.version, platform: platform, executablePath: executable, sha256: digest,
                installedAtEpochSeconds: Int(Date().timeIntervalSince1970))
            try writeRecord(record)
            return record
        } catch {
            try? files.removeItem(atPath: final)
            throw ABError(.engineError, "cannot activate the installed browser: \(error)")
        }
    }

    private func readRecord() throws(ABError) -> InstalledBrowserRecord? {
        guard let data = FileManager.default.contents(atPath: paths.currentBrowserManifestPath) else { return nil }
        return try InstalledBrowserRecord.decode([UInt8](data))
    }

    /// Atomic replace. The directory is `0700`, so the file is private even before the mode change.
    private func writeRecord(_ record: InstalledBrowserRecord) throws {
        let path = paths.currentBrowserManifestPath
        try Data(try record.encoded()).write(to: URL(fileURLWithPath: path), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    // MARK: Tools

    private func fetch(
        _ url: String, to file: String, staging: String, maxSeconds: Int
    ) async throws(ABError) {
        var arguments = [
            "--fail", "--silent", "--show-error", "--location", "--proto", "=https,http", "--proto-redir", "=https",
            "--connect-timeout", "30", "--max-time", String(maxSeconds), "--output", file
        ]
        if url.hasPrefix("http://") {
            arguments += ["--noproxy", "*"]
        }
        try await run("curl", arguments + ["--url", url], staging: staging)
    }

    /// Runs `tool` to completion. Its output goes to a log in `staging`; the tail of the log explains a failure.
    private func run(_ tool: String, _ arguments: [String], staging: String) async throws(ABError) {
        let executable = try locateTool(tool)
        let log = staging + "/\(tool).log"
        let childEnvironment = environment.filter { key, _ in
            Self.forwardedEnvironment.contains(key) || key.lowercased().hasSuffix("_proxy")
        }
        let status: ExitStatus
        do {
            let pid = try ProcessSpawner.spawn(
                SpawnRequest(
                    executable: executable, arguments: arguments, environment: childEnvironment, outputPath: log))
            let child = ChildProcess(pid: pid)
            status = try await withTaskCancellationHandler {
                try await child.waitForExit()
            } onCancel: {
                child.signal(Signals.kill)
            }
        } catch is CancellationError {
            throw ABError(.interrupted, "install interrupted")
        } catch {
            throw ABError(.engineError, "cannot run \(tool): \(error)")
        }
        let isDownload = tool == "curl"
        guard status == .exited(code: 0) else {
            let tail = (try? String(contentsOfFile: log, encoding: .utf8))?.suffix(600) ?? ""
            throw ABError(
                .engineError, "\(tool) failed (\(status)): \(tail)".trimmingCharacters(in: .whitespacesAndNewlines),
                hint: isDownload ? "check the network connection and the URL" : "check that the archive is a zip file",
                retryable: isDownload)
        }
    }

    private func locateTool(_ name: String) throws(ABError) -> String {
        let searched = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + Self.toolDirectories
        guard let found = searched.map({ $0 + "/" + name }).first(where: FileManager.default.isExecutableFile) else {
            throw ABError(
                .engineError, "`\(name)` is required to install a browser but was not found on PATH",
                hint: "install \(name) and retry")
        }
        return found
    }

    /// Streams the file through SHA-256 in 1 MiB chunks.
    private static func digest(ofFileAt path: String) throws(ABError) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw ABError(.engineError, "cannot read the downloaded archive")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update([UInt8](chunk))
            }
        } catch {
            throw ABError(.engineError, "cannot read the downloaded archive: \(error)")
        }
        return hasher.hexDigest()
    }
}
