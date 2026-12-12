import Foundation
import Testing

/// The pure targets must stay free of I/O. This check reads their sources and fails on
/// any import or symbol that would let I/O in.
@Suite struct PurityTests {
    private static let allowedImports: [String: Set<String>] = [
        "ABCore": ["Foundation", "ABCore"],
        "ABProtocol": ["Foundation", "ABCore"],
        "ABTUI": ["Foundation", "Observation", "Synchronization", "ABCore", "ABProtocol", "TerminalUI"]
    ]
    private static let forbiddenSymbols = [
        "FileManager", "FileHandle", "Process(", "ProcessInfo", "URLSession", "DispatchQueue", "DispatchSource",
        "Thread.", "NIO"
    ]
    /// `ABTUI` also stays off the platform libc, Apple UI frameworks, the main actor and raw memory:
    /// terminal I/O belongs to `TerminalDriver`, and the render pipeline runs inside `TerminalUI`.
    private static let extraForbiddenSymbols: [String: [String]] = [
        "ABTUI": ["Darwin", "Glibc", "Musl", "AppKit", "SwiftUI", "MainActor", "Unsafe", "withUnsafe"]
    ]

    /// Built from pieces so this file does not contain the strings it looks for.
    private static let forbiddenMarkers = [
        "swiftlint:" + "disable",
        "swiftlint:" + "ignore",
        "@unchecked" + " Sendable",
        "nonisolated(" + "unsafe)",
        "@" + "preconcurrency"
    ]

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var sourcesDirectory: URL {
        repoRoot.appendingPathComponent("Sources")
    }

    /// Every `.swift` file below `directory`, in a stable order.
    private static func swiftFiles(under directory: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        let files = (enumerator?.allObjects ?? []).compactMap { $0 as? URL }
        return files
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
    }

    @Test(arguments: ["ABCore", "ABProtocol", "ABTUI"])
    func targetIsPure(target: String) throws {
        let directory = Self.sourcesDirectory.appendingPathComponent(target)
        let files = Self.swiftFiles(under: directory)
        let allowed = try #require(Self.allowedImports[target])
        let forbidden = Self.forbiddenSymbols + (Self.extraForbiddenSymbols[target] ?? [])
        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for line in source.split(separator: "\n") {
                let commentStart = line.range(of: "//")?.lowerBound ?? line.endIndex
                let code = line[..<commentStart].trimmingCharacters(in: .whitespaces)
                let words = code.split(separator: " ")
                if let importIndex = words.firstIndex(of: "import"), importIndex + 1 < words.count {
                    let module = String(words[importIndex + 1])
                    #expect(allowed.contains(module), "\(file.lastPathComponent) imports \(module)")
                }
                for symbol in forbidden {
                    #expect(!code.contains(symbol), "\(file.lastPathComponent) uses \(symbol)")
                }
            }
        }
    }

    /// The engine's sources and tests, the BrowserHub package manifest, and the target that joins the engine to
    /// BrowserKit's daemon. BrowserKit itself is in Swift 5 mode and not covered.
    @Test func repositoryHasNoLintSuppressionsOrUnsafeConcurrency() throws {
        let root = Self.repoRoot
        let browserHub = root.deletingLastPathComponent()
        let files = [browserHub.appendingPathComponent("Package.swift")]
            + Self.swiftFiles(under: root.appendingPathComponent("Sources"))
            + Self.swiftFiles(under: root.appendingPathComponent("Tests"))
            + Self.swiftFiles(under: browserHub.appendingPathComponent("Sources/HubDaemon"))
            + Self.swiftFiles(under: browserHub.appendingPathComponent("Tests/HubDaemonTests"))
        #expect(files.count > 1)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let relativePath = String(file.path.dropFirst(root.path.count))
            for marker in Self.forbiddenMarkers {
                #expect(!source.contains(marker), "\(relativePath) contains \(marker)")
            }
        }
    }
}
