import ABCore
import ABSystem
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing

@testable import ABDaemon

@Suite struct ProfileMigrationTests {
    /// A temporary folder with a retired home (`old`) and a BrowserHub home (`new`).
    private struct Homes {
        let root: String
        let paths: AppPaths
        var retired: String { root + "/old" }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ab-migrate-\(UUID().uuidString.prefix(8))").path
            paths = try AppPaths.resolve(environment: ["BROWSERHUB_HOME": root + "/new"], userHome: root)
            try FileManager.default.createDirectory(atPath: paths.profilesDirectory, withIntermediateDirectories: true)
        }
    }

    private static func writeProfile(_ folder: String, cookie: String) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(cookie.utf8).write(to: URL(fileURLWithPath: folder + "/Cookies"))
    }

    private static func cookie(_ folder: String) -> String? {
        FileManager.default.contents(atPath: folder + "/Cookies").flatMap { String(bytes: $0, encoding: .utf8) }
    }

    @Test func copiesOnlyMissingNamedProfilesAndLeavesTheRetiredHome() throws {
        let homes = try Homes()
        defer { try? FileManager.default.removeItem(atPath: homes.root) }
        let retired = homes.retired, paths = homes.paths
        try Self.writeProfile(retired + "/profiles/work", cookie: "old-work")
        try Self.writeProfile(retired + "/profiles/kept", cookie: "old-kept")
        try Self.writeProfile(retired + "/profiles/.hidden", cookie: "hidden")
        try Self.writeProfile(paths.profilesDirectory + "/kept", cookie: "new-kept")

        let log = ProfileMigration.copyProfiles(from: retired, to: paths.profilesDirectory)

        #expect(log.count == 1 && log[0].hasPrefix("copied profile work"))
        #expect(Self.cookie(paths.profilesDirectory + "/work") == "old-work")
        #expect(Self.cookie(paths.profilesDirectory + "/kept") == "new-kept")
        #expect(!FileManager.default.fileExists(atPath: paths.profilesDirectory + "/.hidden"))
        #expect(Self.cookie(retired + "/profiles/work") == "old-work")
        #expect(ProfileMigration.copyProfiles(from: retired, to: paths.profilesDirectory).isEmpty)
    }

    /// The lock is held by a child process, as a running froloth-browserd holds it, and is released when that
    /// process has exited. Holding it in this process instead would be flaky: while another test spawns a child,
    /// macOS briefly copies this process's descriptors into it, so a lock closed here can stay held for a moment.
    @Test func aProfileHeldByARunningRetiredDaemonIsRefusedWithAHint() async throws {
        let homes = try Homes()
        defer { try? FileManager.default.removeItem(atPath: homes.root) }
        let retired = homes.retired, paths = homes.paths
        try Self.writeProfile(retired + "/profiles/work", cookie: "old-work")
        try FileManager.default.createDirectory(atPath: retired + "/run", withIntermediateDirectories: true)
        let profile = try ProfileName("work")
        let standIn = try Self.retiredDaemonStandIn(holding: AppPaths.retiredInstanceLockPath(home: retired))
        defer { standIn.signal(Signals.kill, group: true) }
        do {
            try ProfileMigration.requireCopied(profile, paths: paths, retiredHome: retired)
            Issue.record("a profile held by the retired daemon was accepted")
        } catch {
            #expect(error.code == .profileInUse)
            #expect(error.hint?.contains("froloth-browserd") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: paths.profilesDirectory + "/work"))

        standIn.signal(Signals.kill, group: true)
        #expect(try await standIn.waitForExit() == .signaled(signal: Signals.kill))
        do {
            try ProfileMigration.requireCopied(profile, paths: paths, retiredHome: retired)
        } catch {
            let why = "not copied after the retired daemon exited: \(error.details ?? [:]); the lock is now "
                + Self.lockState(retired)
            Issue.record(Comment(rawValue: why))
        }
        #expect(Self.cookie(paths.profilesDirectory + "/work") == "old-work")
    }

    /// A lock that cannot be tried is reported as such, never as a retired daemon that still runs.
    @Test func anUncheckableLockIsNotMistakenForARunningDaemon() throws {
        let homes = try Homes()
        defer { try? FileManager.default.removeItem(atPath: homes.root) }
        try Self.writeProfile(homes.retired + "/profiles/work", cookie: "old-work")
        // A folder where the lock file belongs: open(2) fails with EISDIR.
        try FileManager.default.createDirectory(
            atPath: AppPaths.retiredInstanceLockPath(home: homes.retired), withIntermediateDirectories: true)
        let lines = ProfileMigration.copyProfiles(from: homes.retired, to: homes.paths.profilesDirectory)
        #expect(lines.count == 1 && lines[0].contains("cannot check its daemon lock"), "\(lines)")
        #expect(!FileManager.default.fileExists(atPath: homes.paths.profilesDirectory + "/work"))
    }

    private static func lockState(_ retired: String) -> String {
        do {
            return try FileLock.tryAcquire(path: AppPaths.retiredInstanceLockPath(home: retired)) == nil
                ? "held" : "free"
        } catch {
            return "untryable (\(error))"
        }
    }

    /// A `/bin/sleep` that holds an exclusive `flock` on `path`. This process takes the lock, maps the descriptor
    /// into the child and closes its own copy, so only the child holds it.
    private static func retiredDaemonStandIn(holding path: String) throws -> ChildProcess {
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        try #require(descriptor >= 0)
        defer { Descriptor.closeQuietly(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return ChildProcess(
            pid: try ProcessSpawner.spawn(
                SpawnRequest(
                    executable: "/bin/sleep", arguments: ["60"], environment: [:],
                    descriptorMap: [DescriptorMapping(parent: descriptor, child: 3)])))
    }
}
