internal import ABCore
public import ABDaemon
internal import ABSystem
internal import ABWebKit
public import BrowserKit
internal import Darwin
public import Foundation
internal import Synchronization

/// The automated Chrome engine inside the BrowserHub daemon. It serves the JSON-RPC connections of the
/// automated Chrome commands of `browserctl` and its terminal browser, and puts their writes in the daemon's queue.
/// BrowserKit's daemon keeps the lock, the socket, the peer check and the lifetime. BrowserKit calls it from
/// several threads; its mutable state is behind mutexes.
public final class AutomatedChromeExtension: DaemonExtension, Sendable {
    private let configuration: DaemonConfiguration
    private let shutdown = ShutdownRequest()
    private let hosted = Mutex<HostedDaemon?>(nil)
    private let stopped = Mutex(false)
    private let automatedChrome = AutomatedChromeEngine()
    private let chromiumRoute: ChromiumBackendRoute
    private let webKitRoute = WebKitBackendRoute()

    public init(configuration: DaemonConfiguration) {
        self.configuration = configuration
        chromiumRoute = ChromiumBackendRoute(
            chrome: automatedChrome, environment: configuration.environment, home: configuration.paths.home)
        let home = configuration.paths.home
        DispatchQueue.main.async { MainActor.assumeIsolated { WebKitHost.shared.configure(home: home) } }
    }

    public func start(coordination: QueueCoordination, exit: @escaping @Sendable () -> Never) {
        let turns = QueueTurns(coordination)
        let started: Result<HostedDaemon, ABError> = waitFor { [configuration, shutdown] in
            do throws(ABError) {
                return .success(try await HostedDaemon.start(
                    configuration: configuration, shutdown: shutdown, turns: turns))
            } catch {
                return .failure(error)
            }
        }
        switch started {
        case .success(let daemon):
            hosted.withLock { $0 = daemon }
            automatedChrome.attach(daemon)
        case .failure(let error):
            Self.log("startup failed: \(error.message)")
            Darwin.exit(1)
        }
        Self.log("listening pid=\(getpid()) build=\(configuration.buildID)")
        // `daemon.stop`, SIGTERM and SIGINT close the browsers before the process ends.
        Thread.detachNewThread { [self, shutdown] in
            waitFor { await shutdown.requested() }
            stop()
            exit()
        }
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler { [shutdown] in shutdown.trigger() }
            source.resume()
            Self.signalSources.withLock { $0.append(source) }
        }
    }

    /// The `browser` tool's `automated_chrome` engine, on the same sessions as the JSON-RPC connections.
    public var hostedEngines: [String: any HostedEngine] {
        [
            AutomatedChrome.engine: automatedChrome, backendEngineName("chromium"): chromiumRoute,
            backendEngineName("webkit"): webKitRoute
        ]
    }

    /// A connection is the engine's when its first line is a JSON-RPC request. BrowserHub's own clients
    /// start with `{"hello": …}` or `{"status": …}` and never send `jsonrpc`.
    public func claims(_ line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
        return object["jsonrpc"] != nil
    }

    public func serve(_ fd: Int32) {
        guard let daemon = hosted.withLock({ $0 }) else {
            close(fd)
            return
        }
        let peer = Self.peer(of: fd)
        waitFor { await daemon.serve(socket: fd, peer: peer) }
    }

    public var keepsDaemonAlive: Bool {
        guard let daemon = hosted.withLock({ $0 }) else { return false }
        return waitFor { await daemon.hasWork }
    }

    public func stop() {
        guard stopped.withLock({ was in defer { was = true }; return !was }),
            let daemon = hosted.withLock({ $0 })
        else { return }
        Self.log("shutting down")
        waitFor { await daemon.stop() }
    }

    /// The process at the other end of a Unix socket, as the kernel reports it.
    static func peer(of fd: Int32) -> PeerProcess? {
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return nil }
        return PeerProcess(pid: pid, startTime: processStartTime(pid))
    }

    private static let signalSources = Mutex<[any DispatchSourceSignal]>([])

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("\(Date().ISO8601Format()) \(message)\n".utf8))
    }
}

/// The error line for the first retired `froloth-browser` variable set in `environment`, or nil. The `browser` tool
/// path checks it before it starts the daemon, which refuses these variables with no terminal to say why.
public func retiredEnvironmentError(_ environment: [String: String]) -> String? {
    let setsRetired = AppPaths.retiredEnvironment.contains { environment[$0.name]?.isEmpty == false }
    do {
        _ = try AppPaths.resolve(environment: environment, userHome: CurrentProcess.userHomeDirectory)
        return nil
    } catch where setsRetired {
        return "error: \(error.message)" + (error.hint.map { "\nhint: \($0)" } ?? "")
    } catch {
        return nil
    }
}

/// `browserctl daemon`: BrowserKit's daemon with the automated Chrome engine, on the home both share.
/// Exits with status 2 when a setting is invalid, before it takes the lock.
public func runHubDaemon(
    executable: String,
    menu: DaemonActivity? = nil
) -> Never {
    let environment = CurrentProcess.environment
    let configuration: DaemonConfiguration
    do {
        let paths = try AppPaths.resolve(environment: environment, userHome: CurrentProcess.userHomeDirectory)
        configuration = try DaemonConfiguration(
            paths: paths, buildID: BuildIdentity.ofExecutable(atPath: executable), environment: environment,
            retiredHome: AppPaths.retiredHomeToCopy(
                environment: environment, userHome: CurrentProcess.userHomeDirectory))
    } catch {
        FileHandle.standardError.write(Data("browserctl daemon: \(error.message)\n".utf8))
        exit(ExitCode.usage.rawValue)
    }
    let idle = configuration.idleExitAfter.components
    runBrowserDaemon(
        home: BrowserHome(folder: URL(fileURLWithPath: configuration.paths.home)),
        idleSeconds: Double(idle.seconds) + Double(idle.attoseconds) / 1e18,
        daemonExtension: AutomatedChromeExtension(configuration: configuration), menu: menu)
}
