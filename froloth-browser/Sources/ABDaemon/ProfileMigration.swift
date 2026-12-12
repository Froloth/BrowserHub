internal import ABCore
internal import ABSystem
internal import Foundation

/// Named profiles of the retired froloth-browserd home, copied into the BrowserHub home once. The retired
/// folder is never changed: the person removes it when they no longer need it.
enum ProfileMigration {
    /// Copies every named profile in `retiredHome` that `profiles` lacks. Nothing is copied while a
    /// froloth-browserd still holds the retired home, since its browsers may be writing those profiles.
    /// Returns lines for the daemon log.
    static func copyProfiles(from retiredHome: String, to profiles: String) -> [String] {
        let manager = FileManager.default
        let source = retiredHome + "/profiles"
        let pending = ((try? manager.contentsOfDirectory(atPath: source)) ?? []).sorted().filter { name in
            (try? ProfileName(name)) != nil && !manager.fileExists(atPath: profiles + "/" + name)
        }
        guard !pending.isEmpty else { return [] }
        let lock: FileLock?
        switch retiredDaemonLock(retiredHome) {
        case .free(let held): lock = held
        case .heldByRetiredDaemon:
            return ["not copying \(pending.count) profile(s) from \(retiredHome): a froloth-browserd still runs there"]
        }
        defer { withExtendedLifetime(lock) {} }
        return pending.map { name in
            let staging = profiles + "/." + name + ".copying"
            try? manager.removeItem(atPath: staging)
            do {
                try manager.copyItem(atPath: source + "/" + name, toPath: staging)
                try manager.moveItem(atPath: staging, toPath: profiles + "/" + name)
                return "copied profile \(name) from \(retiredHome)"
            } catch {
                try? manager.removeItem(atPath: staging)
                return "could not copy profile \(name) from \(retiredHome): \(error.localizedDescription)"
            }
        }
    }

    /// Refuses a named profile that is still only in the retired home, instead of starting it empty.
    static func requireCopied(_ profile: ProfileName, paths: AppPaths, retiredHome: String) throws(ABError) {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: paths.profileDirectory(profile)) else { return }
        guard manager.fileExists(atPath: retiredHome + "/profiles/" + profile.rawValue) else { return }
        for line in copyProfiles(from: retiredHome, to: paths.profilesDirectory) { Daemon.log(line) }
        guard !manager.fileExists(atPath: paths.profileDirectory(profile)) else { return }
        throw ABError(
            .profileInUse,
            "profile \(profile.rawValue) is still only in the retired froloth-browser home \(retiredHome)",
            hint: "stop the old froloth-browserd (froloth-browser daemon stop from the old build, or quit it), "
                + "then retry; the profile is copied on the next try")
    }

    private enum RetiredLock {
        case free(FileLock?)
        case heldByRetiredDaemon
    }

    private static func retiredDaemonLock(_ retiredHome: String) -> RetiredLock {
        let path = AppPaths.retiredInstanceLockPath(home: retiredHome)
        // No lock file: no froloth-browserd ever ran there, so none runs now.
        guard FileManager.default.fileExists(atPath: path) else { return .free(nil) }
        guard let held = try? FileLock.tryAcquire(path: path) else { return .heldByRetiredDaemon }
        return .free(held)
    }
}
