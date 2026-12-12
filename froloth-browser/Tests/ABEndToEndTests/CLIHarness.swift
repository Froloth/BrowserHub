import ABCore
import ABProtocol
import ABSystem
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

/// Runs a child process to completion using `ABSystem` pipes when no working-directory change is needed,
/// falling back to `Foundation.Process` when `currentDirectory` is given.
/// Both pipes are drained on global queues so a chatty child can never fill a pipe and stall.
enum ProcessRunner {
    private struct LaunchSpec {
        var executable: URL
        var arguments: [String]
        var environment: [String: String]?
        var currentDirectory: URL?
        var standardInput: Data?
        var timeout: DispatchTimeInterval
    }

    private struct DirectPipes {
        let stdout: (readEnd: CInt, writeEnd: CInt)
        let stderr: (readEnd: CInt, writeEnd: CInt)
        let stdin: (readEnd: CInt, writeEnd: CInt)?

        var mapping: [DescriptorMapping] {
            var list = [
                DescriptorMapping(parent: stdout.writeEnd, child: 1),
                DescriptorMapping(parent: stderr.writeEnd, child: 2)
            ]
            if let stdin {
                list.append(DescriptorMapping(parent: stdin.readEnd, child: 0))
            }
            return list
        }

        static func open(needsStdin: Bool) throws -> Self {
            let stdoutPipe = try Descriptor.makePipe()
            let stderrPipe: (readEnd: CInt, writeEnd: CInt)
            do {
                stderrPipe = try Descriptor.makePipe()
            } catch {
                Descriptor.closeQuietly(stdoutPipe.readEnd)
                Descriptor.closeQuietly(stdoutPipe.writeEnd)
                throw error
            }
            guard needsStdin else { return Self(stdout: stdoutPipe, stderr: stderrPipe, stdin: nil) }
            do {
                return Self(stdout: stdoutPipe, stderr: stderrPipe, stdin: try Descriptor.makePipe())
            } catch {
                Descriptor.closeQuietly(stdoutPipe.readEnd)
                Descriptor.closeQuietly(stdoutPipe.writeEnd)
                Descriptor.closeQuietly(stderrPipe.readEnd)
                Descriptor.closeQuietly(stderrPipe.writeEnd)
                throw error
            }
        }

        func closeChildEnds() {
            Descriptor.closeQuietly(stdout.writeEnd)
            Descriptor.closeQuietly(stderr.writeEnd)
            if let stdin { Descriptor.closeQuietly(stdin.readEnd) }
        }

        func closeAll() {
            Descriptor.closeQuietly(stdout.readEnd)
            Descriptor.closeQuietly(stdout.writeEnd)
            Descriptor.closeQuietly(stderr.readEnd)
            Descriptor.closeQuietly(stderr.writeEnd)
            if let stdin {
                Descriptor.closeQuietly(stdin.readEnd)
                Descriptor.closeQuietly(stdin.writeEnd)
            }
        }
    }

    /// Returns nil when the process did not exit within `timeout`; it is terminated first.
    static func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        standardInput: Data? = nil,
        timeout: DispatchTimeInterval = .seconds(60)
    ) throws -> ProcessOutput? {
        let spec = LaunchSpec(
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            standardInput: standardInput,
            timeout: timeout
        )
        return spec.currentDirectory == nil ? try runDirect(spec) : try runWithFoundation(spec)
    }

    private static func runDirect(_ spec: LaunchSpec) throws -> ProcessOutput? {
        let pipes = try DirectPipes.open(needsStdin: spec.standardInput != nil)
        let pid: Int32
        do {
            pid = try ProcessSpawner.spawn(
                SpawnRequest(
                    executable: spec.executable.path,
                    arguments: spec.arguments,
                    environment: spec.environment ?? CurrentProcess.environment,
                    descriptorMap: pipes.mapping,
                    detachment: .processGroup
                )
            )
        } catch {
            pipes.closeAll()
            throw error
        }
        let child = ChildProcess(pid: pid)
        pipes.closeChildEnds()
        return collectDirectOutput(child, pipes: pipes, spec: spec)
    }

    private static func collectDirectOutput(
        _ child: ChildProcess,
        pipes: DirectPipes,
        spec: LaunchSpec
    ) -> ProcessOutput? {
        let statusBox = Mutex<Int32>(0)
        let exited = DispatchSemaphore(value: 0)
        child.onExit { status in
            let code: Int32 = switch status {
            case .exited(let value): value
            case .signaled(let signal): 128 + signal
            }
            statusBox.withLock { $0 = code }
            exited.signal()
        }
        let outputBuffer = Mutex<Data>(Data())
        let errorBuffer = Mutex<Data>(Data())
        let ioGroup = DispatchGroup()
        if let stdin = pipes.stdin, let standardInput = spec.standardInput {
            writeInput(stdin.writeEnd, data: standardInput, group: ioGroup)
        }
        drainDescriptor(pipes.stdout.readEnd, group: ioGroup) { data in outputBuffer.withLock { $0 = data } }
        drainDescriptor(pipes.stderr.readEnd, group: ioGroup) { data in errorBuffer.withLock { $0 = data } }
        if exited.wait(timeout: .now() + spec.timeout) == .timedOut {
            terminateAndWait(child, exited: exited)
            ioGroup.wait()
            return nil
        }
        ioGroup.wait()
        return ProcessOutput(
            status: statusBox.withLock { $0 },
            stdout: outputBuffer.withLock { $0 },
            stderr: errorBuffer.withLock { $0 }
        )
    }

    private static func terminateAndWait(_ child: ChildProcess, exited: DispatchSemaphore) {
        child.signal(Signals.terminate, group: true)
        if exited.wait(timeout: .now() + .seconds(5)) == .timedOut {
            child.signal(Signals.kill, group: true)
            _ = exited.wait(timeout: .now() + .seconds(2))
        }
    }

    private static func writeInput(_ fd: CInt, data: Data, group: DispatchGroup) {
        group.enter()
        let bytes = Array(data)
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                Descriptor.closeQuietly(fd)
                group.leave()
            }
            Descriptor.writeAllQuietly(fd, bytes)
        }
    }

    private static func drainDescriptor(
        _ fd: CInt,
        group: DispatchGroup,
        into sink: @escaping @Sendable (Data) -> Void
    ) {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                Descriptor.closeQuietly(fd)
                group.leave()
            }
            sink(Data(Descriptor.readToEnd(fd)))
        }
    }

    private static func runWithFoundation(_ spec: LaunchSpec) throws -> ProcessOutput? {
        let process = Process()
        process.executableURL = spec.executable
        process.arguments = spec.arguments
        if let environment = spec.environment { process.environment = environment }
        if let currentDirectory = spec.currentDirectory { process.currentDirectoryURL = currentDirectory }
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let input = spec.standardInput.map { _ in Pipe() }
        if let input { process.standardInput = input }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        defer { process.terminationHandler = nil }
        try process.run()
        if let input, let standardInput = spec.standardInput {
            input.fileHandleForWriting.write(standardInput)
            try input.fileHandleForWriting.close()
        }
        let outputBuffer = Mutex<Data>(Data())
        let errorBuffer = Mutex<Data>(Data())
        let ioGroup = DispatchGroup()
        drain(stdout, group: ioGroup) { data in outputBuffer.withLock { $0 = data } }
        drain(stderr, group: ioGroup) { data in errorBuffer.withLock { $0 = data } }
        if exited.wait(timeout: .now() + spec.timeout) == .timedOut {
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
            defer {
                try? handle.close()
                group.leave()
            }
            sink(handle.readDataToEndOfFile())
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
        environment["BROWSERHUB_HOME"] = home
        for retired in AppPaths.retiredEnvironment { environment[retired.name] = nil }
        environment["FROLOTH_BROWSER_SESSION"] = nil
        environment["BROWSERHUB_DAEMON_IDLE_SECONDS"] = nil
        environment.merge(extraEnvironment) { _, extra in extra }
        return environment
    }

    /// Stops the daemon and removes the home directory.
    func cleanUp() {
        _ = try? run("daemon", "stop")
        try? FileManager.default.removeItem(atPath: home)
    }

    static func isAlive(pid: Int) -> Bool {
        guard let pid32 = Int32(exactly: pid) else { return false }
        return ProcessTable.isAlive(pid32)
    }

    /// Sends a signal named like `"-9"` or `"-0"`. Returns true when the signal was delivered.
    @discardableResult
    static func signal(_ signal: String, pid: Int) -> Bool {
        guard let pid32 = Int32(exactly: pid) else { return false }
        let number: Int32? = switch signal {
        case "-0": 0
        case "-9": Signals.kill
        case "-15": Signals.terminate
        default: signal.hasPrefix("-") ? Int32(signal.dropFirst()) : nil
        }
        guard let number else { return false }
        return ProcessTable.sendSignal(number, to: pid32)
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
