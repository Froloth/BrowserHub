import ABCore
import ABSystem
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import Synchronization
import Testing

@testable import ABDaemon

@Suite struct JanitorTests {
    /// A process that leads its own process group, as a browser started by the daemon does.
    private static func spawnSleeper() throws -> ChildProcess {
        ChildProcess(
            pid: try ProcessSpawner.spawn(
                SpawnRequest(
                    executable: "/bin/sleep", arguments: ["60"], environment: [:], descriptorMap: [], outputPath: nil,
                    detachment: .processGroup)))
    }

    private static func makeHome() throws -> AppPaths {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-janitor-\(UUID().uuidString.prefix(8))").path
        let paths = try AppPaths.resolve(environment: ["FROLOTH_BROWSER_HOME": home], userHome: "/nonexistent")
        try FileManager.default.createDirectory(atPath: paths.sessionsDirectory, withIntermediateDirectories: true)
        return paths
    }

    private static func makeSession(_ name: String, in paths: AppPaths, record: BrowserRecord?) throws {
        let directory = paths.sessionsDirectory + "/" + name
        try FileManager.default.createDirectory(atPath: directory + "/profile", withIntermediateDirectories: true)
        record?.write(toSessionDirectory: directory)
    }

    @Test func startTokensTellProcessesApart() throws {
        let own = try #require(ProcessTable.startToken(of: CurrentProcess.pid))
        #expect(ProcessTable.startToken(of: CurrentProcess.pid) == own)
        #expect(ProcessTable.startToken(of: 0) == nil)
        #expect(ProcessTable.startToken(of: 1) == nil)
        #expect(ProcessTable.startToken(of: -1) == nil)
        #expect(!ProcessTable.killGroup(leader: CurrentProcess.pid, startToken: own &+ 1))
    }

    @Test func killsTheRecordedBrowserAndNothingElse() async throws {
        let paths = try Self.makeHome()
        defer { try? FileManager.default.removeItem(atPath: paths.home) }
        let leftover = try Self.spawnSleeper()
        let bystander = try Self.spawnSleeper()
        defer { bystander.signal(Signals.kill, group: true) }
        let leftoverToken = try #require(ProcessTable.startToken(of: leftover.pid))
        let bystanderToken = try #require(ProcessTable.startToken(of: bystander.pid))

        try Self.makeSession(
            "leftover", in: paths,
            record: BrowserRecord(pid: leftover.pid, startToken: leftoverToken, userDataDirectory: "x"))
        // The pid of a live process, but the record is about an earlier process with that pid.
        try Self.makeSession(
            "recycled", in: paths,
            record: BrowserRecord(pid: bystander.pid, startToken: bystanderToken &+ 1, userDataDirectory: "x"))
        try Self.makeSession("no-record", in: paths, record: nil)
        try Self.makeSession("garbage", in: paths, record: nil)
        try Data("not json".utf8).write(to: URL(fileURLWithPath: paths.sessionsDirectory + "/garbage/browser.json"))

        let messages = Mutex<[String]>([])
        await Janitor.sweep(paths: paths) { message in messages.withLock { $0.append(message) } }

        #expect(try await leftover.waitForExit() == .signaled(signal: Signals.kill))
        #expect(bystander.exitStatus == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.sessionsDirectory).isEmpty)
        #expect(messages.withLock { $0 } == ["killed the leftover browser of session leftover, pid \(leftover.pid)"])
    }

    @Test func aHomeWithoutSessionsIsFine() async throws {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/nonexistent/froloth-browser-tests"], userHome: "/nonexistent")
        await Janitor.sweep(paths: paths) { _ in Issue.record("nothing to report") }
    }
}

@Suite struct ProcessSpawnerTests {
    @Test func sessionChildDoesNotInheritOpenNonCloexecDescriptors() throws {
        let pipe = try Descriptor.makePipe()
        defer { Descriptor.closeQuietly(pipe.readEnd) }
        #expect(fcntl(pipe.writeEnd, F_SETFD, 0) == 0)

        let child = ChildProcess(
            pid: try ProcessSpawner.spawn(
                SpawnRequest(
                    executable: "/bin/sleep", arguments: ["60"], environment: [:], detachment: .session
                )
            )
        )
        defer { child.signal(Signals.kill, group: true) }
        Descriptor.closeQuietly(pipe.writeEnd)

        #expect(child.exitStatus == nil)
        #expect(Self.reachesEOF(pipe.readEnd, timeoutMs: 2000))
    }

    @Test func mappedDescriptorSurvivesAcrossGapsWhileUnmappedOnesClose() async throws {
        let leaked = try Descriptor.makePipe()
        defer { Descriptor.closeQuietly(leaked.readEnd) }
        #expect(fcntl(leaked.writeEnd, F_SETFD, 0) == 0)
        let mapped = try Descriptor.makePipe()
        defer { Descriptor.closeQuietly(mapped.readEnd) }

        let child = ChildProcess(
            pid: try ProcessSpawner.spawn(
                SpawnRequest(
                    executable: "/bin/sleep",
                    arguments: ["60"],
                    environment: [:],
                    descriptorMap: [DescriptorMapping(parent: mapped.writeEnd, child: 5)],
                    detachment: .session
                )
            )
        )
        defer { child.signal(Signals.kill, group: true) }
        Descriptor.closeQuietly(leaked.writeEnd)
        Descriptor.closeQuietly(mapped.writeEnd)

        #expect(Self.reachesEOF(leaked.readEnd, timeoutMs: 2000))
        #expect(!Self.reachesEOF(mapped.readEnd, timeoutMs: 50))

        child.signal(Signals.kill, group: true)
        #expect(try await child.waitForExit() == .signaled(signal: Signals.kill))
        #expect(Self.reachesEOF(mapped.readEnd, timeoutMs: 2000))
    }

    @Test func repeatedStdioPipeSpawnsCaptureOutputWithoutLeakingDescriptors() async throws {
        for _ in 0..<60 {
            let stdout = try Descriptor.makePipe()
            let stderr = try Descriptor.makePipe()
            let pid: Int32
            do {
                pid = try ProcessSpawner.spawn(
                    SpawnRequest(
                        executable: "/bin/echo",
                        arguments: ["hello"],
                        environment: [:],
                        descriptorMap: [
                            DescriptorMapping(parent: stdout.writeEnd, child: 1),
                            DescriptorMapping(parent: stderr.writeEnd, child: 2)
                        ],
                        detachment: .processGroup
                    )
                )
            } catch {
                Descriptor.closeQuietly(stdout.readEnd)
                Descriptor.closeQuietly(stdout.writeEnd)
                Descriptor.closeQuietly(stderr.readEnd)
                Descriptor.closeQuietly(stderr.writeEnd)
                throw error
            }
            let child = ChildProcess(pid: pid)
            Descriptor.closeQuietly(stdout.writeEnd)
            Descriptor.closeQuietly(stderr.writeEnd)
            let output = Descriptor.readToEnd(stdout.readEnd)
            let errors = Descriptor.readToEnd(stderr.readEnd)
            Descriptor.closeQuietly(stdout.readEnd)
            Descriptor.closeQuietly(stderr.readEnd)
            #expect(try await child.waitForExit() == .exited(code: 0))
            #expect(String(bytes: output, encoding: .utf8) == "hello\n")
            #expect(errors.isEmpty)
        }

        let after = try Descriptor.makePipe()
        Descriptor.closeQuietly(after.readEnd)
        Descriptor.closeQuietly(after.writeEnd)
        let scratchProbe = fcntl(0, F_DUPFD_CLOEXEC, 64)
        if scratchProbe >= 0 { Descriptor.closeQuietly(scratchProbe) }
        #expect(after.readEnd < 120)
        #expect(scratchProbe >= 64 && scratchProbe < 110)
    }

    private static func reachesEOF(_ fd: CInt, timeoutMs: Int32) -> Bool {
        var target = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var ready: CInt
        repeat {
            ready = poll(&target, 1, timeoutMs)
        } while ready == -1 && errno == EINTR
        guard ready > 0 else { return false }
        var byte: UInt8 = 0
        return read(fd, &byte, 1) == 0
    }
}

@Suite struct DaemonConfigurationTests {
    private static func configuration(_ environment: [String: String]) throws -> DaemonConfiguration {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/nonexistent/froloth-browser-tests"], userHome: "/nonexistent")
        return try DaemonConfiguration(paths: paths, buildID: "test", environment: environment)
    }

    @Test func idleTimesHaveDefaultsAndCanBeSet() throws {
        let defaults = try Self.configuration([:])
        #expect(defaults.idleExitAfter == .seconds(300))
        #expect(defaults.sessionIdleAfter == .seconds(1800))
        let custom = try Self.configuration([
            "FROLOTH_BROWSER_DAEMON_IDLE_SECONDS": "7", "FROLOTH_BROWSER_SESSION_IDLE_SECONDS": "86400"
        ])
        #expect(custom.idleExitAfter == .seconds(7))
        #expect(custom.sessionIdleAfter == .seconds(86400))
    }

    @Test(arguments: ["0", "-1", "86401", "1.5", "soon", " 5"])
    func idleTimesOutsideTheRangeAreRejected(value: String) {
        for key in ["FROLOTH_BROWSER_DAEMON_IDLE_SECONDS", "FROLOTH_BROWSER_SESSION_IDLE_SECONDS"] {
            let error = #expect(throws: ABError.self) { try Self.configuration([key: value]) }
            #expect(error?.code == .invalidArguments)
            #expect(error?.message == "\(key) must be a whole number from 1 to 86400")
        }
    }
}
