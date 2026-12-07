import ABCore
import ABDaemon
import ABSystem
import Foundation

@main
enum DaemonMain {
    static func main() {
        // Signals are blocked before any other thread exists, so every thread inherits the mask
        // and the main thread below is the only place they are received.
        let shutdownSignals = [Signals.terminate, Signals.interrupt]
        Signals.block(shutdownSignals)

        let environment = CurrentProcess.environment
        let configuration: DaemonConfiguration
        do {
            configuration = try DaemonConfiguration(
                paths: try AppPaths.resolve(environment: environment, userHome: CurrentProcess.userHomeDirectory),
                buildID: BuildIdentity.ofExecutable(
                    atPath: CurrentProcess.executablePath() ?? CommandLine.arguments[0]),
                environment: environment
            )
        } catch {
            FileHandle.standardError.write(Data("froloth-browserd: \(error.message)\n".utf8))
            exit(ExitCode.usage.rawValue)
        }
        let shutdown = ShutdownRequest()

        // Detached: the main thread never runs jobs again, it only waits for signals.
        Task.detached {
            let code = await Daemon.run(configuration: configuration, shutdown: shutdown)
            exit(code)
        }

        Signals.waitForever(shutdownSignals) { _ in
            shutdown.trigger()
        }
    }
}
