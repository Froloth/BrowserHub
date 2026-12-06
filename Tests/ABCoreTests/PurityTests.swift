import Foundation
import Testing

/// The pure targets must stay free of I/O. This check reads their sources and fails on
/// any import or symbol that would let I/O in.
@Suite struct PurityTests {
    private static let allowedImports: Set<String> = ["Foundation", "ABCore"]
    private static let forbiddenSymbols = [
        "FileManager", "FileHandle", "Process(", "ProcessInfo", "URLSession", "DispatchQueue", "DispatchSource",
        "Thread.", "NIO",
    ]

    private static var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    @Test(arguments: ["ABCore", "ABProtocol"])
    func targetIsPure(target: String) throws {
        let directory = Self.sourcesDirectory.appendingPathComponent(target)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for line in source.split(separator: "\n") {
                let commentStart = line.range(of: "//")?.lowerBound ?? line.endIndex
                let code = line[..<commentStart].trimmingCharacters(in: .whitespaces)
                let words = code.split(separator: " ")
                if let importIndex = words.firstIndex(of: "import"), importIndex + 1 < words.count {
                    let module = String(words[importIndex + 1])
                    #expect(Self.allowedImports.contains(module), "\(file.lastPathComponent) imports \(module)")
                }
                for symbol in Self.forbiddenSymbols {
                    #expect(!code.contains(symbol), "\(file.lastPathComponent) uses \(symbol)")
                }
            }
        }
    }
}
