import ABCore
import ABProtocol
import Dispatch
import Foundation
import Synchronization
import Testing

private final class BundleToken {}

/// What a finished child process wrote and how it exited.
struct ProcessOutput {
    var status: Int32
    var stdout: Data
    var stderr: Data
}

/// Runs a child process to completion without blocking on `Process.waitUntilExit()`.
/// Both pipes are drained on global queues so a chatty child can never fill a pipe and stall.
enum ProcessRunner {
    /// Returns nil when the process did not exit within `timeout`; it is terminated first.
    static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        standardInput: Data? = nil,
        timeout: DispatchTimeInterval = .seconds(60)
    ) throws -> ProcessOutput? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let input = standardInput.map { _ in Pipe() }
        if let input {
            process.standardInput = input
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exited.signal()
        }
        try process.run()
        if let input, let standardInput {
            input.fileHandleForWriting.write(standardInput)
            try input.fileHandleForWriting.close()
        }
        let outputBuffer = Mutex<Data>(Data())
        let errorBuffer = Mutex<Data>(Data())
        let ioGroup = DispatchGroup()
        drain(stdout, group: ioGroup) { data in outputBuffer.withLock { $0 = data } }
        drain(stderr, group: ioGroup) { data in errorBuffer.withLock { $0 = data } }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + .seconds(5))
            ioGroup.wait()
            return nil
        }
        ioGroup.wait()
        return ProcessOutput(
            status: process.terminationStatus,
            stdout: outputBuffer.withLock { $0 },
            stderr: errorBuffer.withLock { $0 }
        )
    }

    private static func drain(_ pipe: Pipe, group: DispatchGroup, into sink: @escaping @Sendable (Data) -> Void) {
        group.enter()
        let handle = pipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            sink(handle.readDataToEndOfFile())
            group.leave()
        }
    }
}

extension String {
    /// Decodes process output; invalid UTF-8 yields an empty string.
    init(processOutput data: Data) {
        self = String(bytes: data, encoding: .utf8) ?? ""
    }
}

/// Runs the built `froloth-browser` binary against a private home directory.
struct CLI: Sendable {
    struct Result {
        var status: Int32
        var stdout: String
        var stderr: String

        /// The JSON envelope printed with `--json`.
        func envelope() throws -> CLIEnvelope {
            try JSONCoding.decode(CLIEnvelope.self, from: Array(stdout.utf8))
        }
    }

    let home: String
    /// Extra environment for every command. The daemon inherits it from the command that starts it.
    var extraEnvironment: [String: String] = [:]

    /// Directory that holds the built executables: the parent of the test bundle.
    static var productsDirectory: URL {
        #if os(macOS)
        Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        #else
        Bundle.main.bundleURL
        #endif
    }

    static var isBrowserAvailable: Bool {
        if let override = ProcessInfo.processInfo.environment["FROLOTH_BROWSER_CHROME"] {
            return FileManager.default.isExecutableFile(atPath: override)
        }
        return ["Google Chrome for Testing", "Google Chrome", "Chromium", "Microsoft Edge"].contains { name in
            FileManager.default.isExecutableFile(atPath: "/Applications/\(name).app/Contents/MacOS/\(name)")
        }
    }

    init(browser: TestBrowser? = nil) {
        extraEnvironment = browser?.environment ?? [:]
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-e2e-\(UUID().uuidString.prefix(8))").path
    }

    func run(_ arguments: String...) throws -> Result {
        try run(arguments)
    }

    func run(_ arguments: [String], standardInput: Data? = nil) throws -> Result {
        let output = try ProcessRunner.run(
            Self.productsDirectory.appendingPathComponent("froloth-browser"),
            arguments: arguments,
            environment: buildEnvironment(),
            standardInput: standardInput
        )
        guard let output else {
            throw ABError(.timeout, "froloth-browser \(arguments.joined(separator: " ")) timed out")
        }
        return Result(
            status: output.status,
            stdout: String(processOutput: output.stdout),
            stderr: String(processOutput: output.stderr)
        )
    }

    func runAsync(_ arguments: [String]) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Swift.Result { try self.run(arguments) })
            }
        }
    }

    private func buildEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["FROLOTH_BROWSER_HOME"] = home
        environment["FROLOTH_BROWSER_SOCKET"] = nil
        environment["FROLOTH_BROWSER_SESSION"] = nil
        environment["FROLOTH_BROWSER_DAEMON_IDLE_SECONDS"] = nil
        environment.merge(extraEnvironment) { _, extra in extra }
        return environment
    }

    /// Stops the daemon and removes the home directory.
    func cleanUp() {
        _ = try? run("daemon", "stop")
        try? FileManager.default.removeItem(atPath: home)
    }

    static func isAlive(pid: Int) -> Bool {
        signal("-0", pid: pid)
    }

    /// Runs `/bin/kill`. Returns true when the signal was delivered.
    @discardableResult
    static func signal(_ signal: String, pid: Int) -> Bool {
        let output = try? ProcessRunner.run(
            URL(fileURLWithPath: "/bin/kill"),
            arguments: [signal, String(pid)],
            timeout: .seconds(10)
        )
        return output?.status == 0
    }

    static func waitUntilGone(pid: Int, within limit: Duration) async -> Duration? {
        let clock = ContinuousClock()
        let started = clock.now
        while clock.now - started < limit {
            if !isAlive(pid: pid) { return clock.now - started }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}

/// The browser a test drives. The stand-in is always there; a real browser only when one is installed.
enum TestBrowser: String, CaseIterable, CustomTestStringConvertible {
    /// `ab-fake-browser`: answers on the DevTools pipe like a browser and needs no desktop session.
    case fake
    case real

    static var available: [Self] {
        CLI.isBrowserAvailable ? [.fake, .real] : [.fake]
    }

    var testDescription: String { rawValue }

    var environment: [String: String] {
        switch self {
        case .fake: ["FROLOTH_BROWSER_CHROME": CLI.productsDirectory.appendingPathComponent("ab-fake-browser").path]
        case .real: [:]
        }
    }
}
