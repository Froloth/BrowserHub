import Foundation
import Testing

/// Keeps the repository clean under the strict SwiftLint configuration at its root.
/// The tests are synchronous: `ProcessRunner` blocks on a semaphore while global queues drain the pipes.
@Suite struct SwiftLintTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var configPath: String {
        repoRoot.appendingPathComponent(".swiftlint.yml").path
    }

    /// Looks in `PATH` first, then in the usual Homebrew locations.
    private static func locateSwiftLint() -> URL? {
        let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0) + "/swiftlint" }
        let candidates = pathDirectories + ["/opt/homebrew/bin/swiftlint", "/usr/local/bin/swiftlint"]
        return candidates
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    private static func lint(
        _ swiftlint: URL, quiet: Bool = true, extraArguments: [String] = []
    ) throws -> ProcessOutput {
        let arguments = ["lint", "--strict"] + (quiet ? ["--quiet"] : []) + ["--config", configPath] + extraArguments
        return try #require(
            try ProcessRunner.run(swiftlint, arguments: arguments, currentDirectory: repoRoot),
            "swiftlint did not finish within 60 seconds"
        )
    }

    @Test func repositoryPassesStrictSwiftLint() throws {
        #if os(macOS)
        let swiftlint = try #require(Self.locateSwiftLint(), "swiftlint must be installed to run the lint gate")
        #else
        guard let swiftlint = Self.locateSwiftLint() else { return }
        #endif
        let output = try Self.lint(swiftlint)
        let stdout = String(processOutput: output.stdout)
        let stderr = String(processOutput: output.stderr)
        #expect(output.status == 0, "swiftlint exited with \(output.status)")
        #expect(stdout.isEmpty, "swiftlint reported:\n\(stdout)")
        #expect(stderr.isEmpty, "swiftlint wrote to stderr:\n\(stderr)")
    }

    /// BrowserKit's folders, in Swift 5 mode, are the only ones the gate skips (PurityTests skips the same).
    private static let swift5Folders: Set<String> = [
        "Sources/BrowserKit", "Sources/browserctl", "Tests/BrowserKitTests"
    ]

    /// The gate lints every Swift file of `Sources` and `Tests` outside BrowserKit's folders, so a folder left out
    /// of the configuration, or a path it no longer matches, fails here instead of passing with nothing linted.
    @Test func strictSwiftLintCoversEveryFolderButBrowserKit() throws {
        #if os(macOS)
        let swiftlint = try #require(Self.locateSwiftLint(), "swiftlint must be installed to run the lint gate")
        #else
        guard let swiftlint = Self.locateSwiftLint() else { return }
        #endif
        let manager = FileManager.default
        let folders = try ["Sources", "Tests"].flatMap { parent in
            try manager.contentsOfDirectory(atPath: Self.repoRoot.appendingPathComponent(parent).path)
                .map { parent + "/" + $0 }
        }
        let covered = folders.filter { !Self.swift5Folders.contains($0) }
        #expect(covered.contains("Sources/HubDaemon") && covered.contains("Tests/HubDaemonTests"))
        let expected = covered.reduce(0) { count, folder in
            let files = manager.enumerator(atPath: Self.repoRoot.appendingPathComponent(folder).path)?.allObjects
            return count + (files ?? []).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.count
        }
        let output = try Self.lint(swiftlint, quiet: false)
        let combined = String(processOutput: output.stdout) + String(processOutput: output.stderr)
        #expect(output.status == 0, "swiftlint exited with \(output.status)")
        #expect(
            combined.contains(" in \(expected) files."), "expected \(expected) linted files:\n\(combined.suffix(300))")
    }

    /// The gate must fail on a real violation; otherwise a broken configuration would pass silently.
    @Test func strictSwiftLintFailsOnIsolatedViolationFixture() throws {
        #if os(macOS)
        let swiftlint = try #require(Self.locateSwiftLint(), "swiftlint must be installed to run the lint gate")
        #else
        guard let swiftlint = Self.locateSwiftLint() else { return }
        #endif
        let fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-swiftlint-fixture-\(UUID().uuidString).swift")
        try Data("let implicitlyUnwrapped: Int! = 1\n".utf8).write(to: fixture)
        defer { try? FileManager.default.removeItem(at: fixture) }

        let output = try Self.lint(swiftlint, extraArguments: [fixture.path])
        let combined = String(processOutput: output.stdout) + String(processOutput: output.stderr)
        #expect(output.status != 0)
        #expect(combined.contains("implicitly_unwrapped_optional"), "swiftlint reported:\n\(combined)")
    }
}
