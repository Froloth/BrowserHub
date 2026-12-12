import ABCore
import ABSystem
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

    @Test func aProfileHeldByARunningRetiredDaemonIsRefusedWithAHint() throws {
        let homes = try Homes()
        defer { try? FileManager.default.removeItem(atPath: homes.root) }
        let retired = homes.retired, paths = homes.paths
        try Self.writeProfile(retired + "/profiles/work", cookie: "old-work")
        try FileManager.default.createDirectory(atPath: retired + "/run", withIntermediateDirectories: true)
        let profile = try ProfileName("work")
        do {
            // Stands in for a froloth-browserd that still runs; released at the end of this block.
            let held = try #require(try FileLock.tryAcquire(path: AppPaths.retiredInstanceLockPath(home: retired)))
            defer { withExtendedLifetime(held) {} }
            do {
                try ProfileMigration.requireCopied(profile, paths: paths, retiredHome: retired)
                Issue.record("a profile held by the retired daemon was accepted")
            } catch {
                #expect(error.code == .profileInUse)
                #expect(error.hint?.contains("froloth-browserd") == true)
            }
            #expect(!FileManager.default.fileExists(atPath: paths.profilesDirectory + "/work"))
        }

        try ProfileMigration.requireCopied(profile, paths: paths, retiredHome: retired)
        #expect(Self.cookie(paths.profilesDirectory + "/work") == "old-work")
    }
}
