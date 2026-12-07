import ABClient
import ABCore
import ABProtocol
import ABSystem
import ABTUI
import ArgumentParser
import Foundation
import Synchronization
import TerminalDriver
import TerminalUI

/// `froloth-browser tui`: interactive terminal interface for watching or taking over a browser session.
struct TUICommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tui",
        abstract: "Open the interactive terminal UI for a browser session.",
        discussion: """
            Shows the tabs of the session, the page as a tree of @eN refs or as pixels, and the action, \
            console and network logs. Press t to take control, Return to act on the focused element, h to \
            hand control back, p for the pixel view, : for a command line, and q to quit. Text typed into \
            a password field is masked: it is never written to the terminal, a log or an event.
            """
    )

    @OptionGroup var options: GlobalOptions

    @Option(name: .long, help: "Owner token of the person at this TUI. Defaults to one for this process.")
    var owner: String?

    mutating func run() async throws {
        do {
            try await open()
        } catch {
            var message = "error: \(error.message) [\(error.code.rawValue)]"
            if let hint = error.hint { message += "\nhint: \(hint)" }
            FileHandle.standardError.write(Data((message + "\n").utf8))
            throw CommandExit(code: error.code.exitCode)
        }
    }

    private func open() async throws(ABError) {
        let context = try CommandContext.make()
        let session = try options.sessionID(environment: context.environment)
        let person = try ControlOwner(owner ?? "tui-\(CurrentProcess.pid)")
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
            throw ABError(
                .invalidArguments, "tui needs an interactive terminal on stdin and stdout",
                hint: "in a script use `froloth-browser snapshot` and `froloth-browser events --watch`")
        }
        var state = BrowserTUIState(session: session)
        state.utcOffsetSeconds = TimeZone.current.secondsFromGMT()
        let controller = TUISessionController(store: ObservableStore(state), context: context, owner: person)
        // Fail on the plain terminal, before the screen is taken, when the session is not there.
        try await controller.checkSession()
        let terminal: LiveTerminalDriver
        do {
            terminal = try LiveTerminalDriver(inputFD: STDIN_FILENO, outputFD: STDOUT_FILENO)
        } catch {
            throw ABError(.invalidArguments, "cannot use the terminal: \(error)")
        }
        let view = BrowserTUIView(store: controller.store, driver: controller.driver)
        do {
            try await TerminalHost.run(rootView: view, driver: terminal)
        } catch is CancellationError {
            // The command was cancelled; leave the session clean below.
        } catch {
            await controller.leave()
            throw ABError(.internalError, "the terminal failed: \(error)")
        }
        await controller.leave()
    }
}

/// Does what the TUI asks of the daemon and writes the answers into the store.
///
/// One task runs the requests in the order they were asked; another follows the event stream of the
/// session and asks for what an event made stale. Nothing runs on a timer: while the session is quiet,
/// both tasks wait.
final class TUISessionController: Sendable {
    private enum Work: Sendable {
        case load
        case refresh
        case intent(BrowserTUIIntent)
    }

    let store: ObservableStore<BrowserTUIState>
    private let context: CommandContext
    private let session: SessionID
    private let owner: ControlOwner
    private let work: AsyncStream<Work>
    private let queue: AsyncStream<Work>.Continuation
    private let retries: AsyncStream<Void>
    private let retry: AsyncStream<Void>.Continuation
    /// What events made stale since the last round of reads. A burst of events becomes one round.
    private let pending = Mutex<TUIRefresh>([])
    private let isStreaming = Mutex(false)
    private let tookControl = Mutex(false)

    init(store: ObservableStore<BrowserTUIState>, context: CommandContext, owner: ControlOwner) {
        let workChannel = AsyncStream.makeStream(of: Work.self)
        let retryChannel = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.store = store
        self.context = context
        self.session = store.state.session
        self.owner = owner
        self.work = workChannel.stream
        self.queue = workChannel.continuation
        self.retries = retryChannel.stream
        self.retry = retryChannel.continuation
        workChannel.continuation.yield(.load)
        retryChannel.continuation.yield()
    }

    var driver: BrowserTUIDriver {
        BrowserTUIDriver(
            dispatch: { [queue] intent in _ = queue.yield(.intent(intent)) },
            watch: { [self] in await watch() })
    }

    /// Reads who controls the session. Throws `session_not_found` when the session is not there.
    func checkSession() async throws(ABError) {
        let params = ControlStatusParams(session: session, owner: owner)
        let status = try await call { connection throws(ABError) in
            try await connection.call(.controlStatus, params: params, as: ControlStatusResult.self)
        }
        store.commit { $0.apply(control: status) }
    }

    /// Leaves the session as it was found: the screencast stopped, and control back with the agent when
    /// this TUI took it.
    func leave() async {
        let state = store.state
        if state.mode == .pixel {
            await screencast(ScreencastParams(session: session, action: .stop))
        }
        if tookControl.withLock({ $0 }), state.lease.isHeldHere {
            let params = ControlHandbackParams(session: session, owner: owner)
            _ = try? await call { connection throws(ABError) in
                try await connection.call(.controlHandback, params: params, as: ControlHandbackResult.self)
            }
        }
    }

    private func watch() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.runWork() }
            group.addTask { await self.followEvents() }
        }
    }

    private func runWork() async {
        for await item in work {
            switch item {
            case .load:
                await load()
            case .refresh:
                await refresh(pending.withLock { waiting in
                    defer { waiting = [] }
                    return waiting
                })
            case .intent(let intent):
                await perform(intent)
            }
        }
    }

    /// Follows the event stream. When it ends, the scene says so and the next retry opens it again.
    private func followEvents() async {
        let params = EventsSubscribeParams(session: session)
        for await _ in retries {
            isStreaming.withLock { $0 = true }
            var failure: ABError?
            do {
                _ = try await call { connection throws(ABError) in
                    try await connection.streamEvents(params) { event in self.receive(event) }
                }
            } catch {
                failure = error
            }
            isStreaming.withLock { $0 = false }
            guard !Task.isCancelled else { return }
            store.commit { state in
                if let failure { state.apply(failure: failure) }
                if case .disconnected = state.connection { return }
                state.connection = .disconnected("the event stream of the session ended")
            }
        }
    }

    private func receive(_ event: SessionEvent) {
        let stale = store.commit { $0.apply(event: event) }
        if !stale.isEmpty { ask(for: stale) }
    }

    private func ask(for stale: TUIRefresh) {
        pending.withLock { $0.formUnion(stale) }
        queue.yield(.refresh)
    }

    private func call<Result: Sendable>(
        _ body: (DaemonConnection) async throws(ABError) -> Result
    ) async throws(ABError) -> Result {
        try await CLIValidation.withExistingSession(session, in: context, body)
    }

    private func fail(_ error: ABError) {
        guard !Task.isCancelled else { return }
        store.commit { $0.apply(failure: error) }
    }
}

// MARK: - Reads

extension TUISessionController {
    /// The first load, and the load after a retry: the history of the logs, then everything else.
    private func load() async {
        let target = session
        let console = ConsoleListParams(session: target, limit: TUIRequests.historyLimit)
        let network = NetworkListParams(session: target, filter: NetworkFilter(limit: TUIRequests.historyLimit))
        store.commit { $0.isBusy = true }
        do {
            let history = try await call { connection throws(ABError) in
                let sessions = try await connection.call(.sessionList, as: SessionListResult.self)
                let entries = try await connection.call(.consoleList, params: console, as: ConsoleListResult.self)
                let records = try await connection.call(.networkList, params: network, as: NetworkListResult.self)
                let headless = sessions.sessions.first { $0.id == target }?.browser.headless
                return History(headless: headless, console: entries.entries, network: records.records)
            }
            store.commit { state in
                state.connection = .connected
                state.headless = history.headless ?? state.headless
                state.seed(console: history.console, network: history.network)
            }
        } catch {
            fail(error)
            return
        }
        await refresh(.everything)
    }

    private struct History: Sendable {
        var headless: Bool?
        var console: [ConsoleEntry]
        var network: [NetworkRecord]
    }

    private func refresh(_ wanted: TUIRefresh) async {
        guard !wanted.isEmpty else { return }
        let mode = store.state.mode
        store.commit { $0.isBusy = true }
        var reading = TUIReading()
        do {
            reading = try await call { connection in await self.read(wanted, mode: mode, on: connection) }
        } catch {
            reading.failure = error
        }
        guard !Task.isCancelled else { return }
        let result = reading
        store.commit { $0.apply(reading: result) }
    }

    /// Reads what is wanted and what the mode shows: the tree in the semantic mode, the frame in the
    /// pixel mode.
    private func read(
        _ wanted: TUIRefresh, mode: BrowserTUIMode, on connection: DaemonConnection
    ) async -> TUIReading {
        var reading = TUIReading()
        do {
            if wanted.contains(.lease) {
                let params = ControlStatusParams(session: session, owner: owner)
                let status = try await connection.call(.controlStatus, params: params, as: ControlStatusResult.self)
                reading.control = status
            }
            if wanted.contains(.tabs) {
                let params = TabListParams(session: session)
                reading.tabs = try await connection.call(.tabList, params: params, as: TabListResult.self).tabs
            }
            if wanted.contains(.snapshot), mode == .semantic {
                let params = TUIRequests.snapshot(session: session)
                reading.snapshot = try await connection.call(.pageSnapshot, params: params, as: Snapshot.self)
            }
            if wanted.contains(.frame), mode == .pixel {
                let params = ScreencastParams(session: session, action: .frame)
                reading.frame = try await connection.call(.pageScreencast, params: params, as: ScreencastResult.self)
            }
        } catch {
            reading.failure = error
        }
        return reading
    }
}

// MARK: - Intents

extension TUISessionController {
    private func perform(_ intent: BrowserTUIIntent) async {
        switch intent {
        case .refresh:
            await reload()
        case .takeover:
            await takeover()
        case .handback:
            await handback()
        case .setMode(.semantic):
            await screencast(ScreencastParams(session: session, action: .stop))
            await refresh([.snapshot, .tabs])
        case let .pixelViewport(cols, rows):
            let cells = TerminalSize(width: cols, height: rows)
            await screencast(TUIRequests.screencastStart(session: session, cells: cells))
        case .setMode(.pixel), .quit:
            // The pixel pane asks for the stream once it knows its size; quitting is the view's.
            break
        default:
            await act(intent)
        }
    }

    /// `r`: reads everything again. After a lost connection it loads from the start and, when the
    /// event stream has ended too, opens it again.
    private func reload() async {
        guard case .disconnected = store.state.connection else {
            await refresh(.everything)
            return
        }
        store.commit { $0.connection = .connecting }
        if !isStreaming.withLock({ $0 }) { retry.yield() }
        await load()
    }

    private func takeover() async {
        let params = ControlTakeoverParams(session: session, owner: owner)
        do {
            let result = try await call { connection throws(ABError) in
                try await connection.call(.controlTakeover, params: params, as: ControlTakeoverResult.self)
            }
            tookControl.withLock { $0 = true }
            store.commit { state in
                state.headless = result.headless
                state.status = result.changed ? "you have control · h hands back" : "you already have control"
            }
        } catch {
            fail(error)
            return
        }
        await refresh(.everything)
    }

    private func handback() async {
        let params = ControlHandbackParams(session: session, owner: owner)
        do {
            _ = try await call { connection throws(ABError) in
                try await connection.call(.controlHandback, params: params, as: ControlHandbackResult.self)
            }
            tookControl.withLock { $0 = false }
            store.commit { $0.status = "control is back with the agent" }
        } catch {
            fail(error)
            return
        }
        await refresh(.everything)
    }

    /// One action of the person on the page. The summary the daemon answers with is already redacted.
    private func act(_ intent: BrowserTUIIntent) async {
        guard let params = intent.humanInput(session: session, owner: owner) else { return }
        store.commit { $0.isBusy = true }
        do {
            let result = try await call { connection throws(ABError) in
                try await connection.call(.controlHumanInput, params: params, as: HumanInputResult.self)
            }
            store.commit { state in
                state.isBusy = false
                state.status = TUIText.sanitized(result.summary)
            }
        } catch {
            fail(error)
            return
        }
        await refresh(.page)
    }

    private func screencast(_ params: ScreencastParams) async {
        do {
            let result = try await call { connection throws(ABError) in
                try await connection.call(.pageScreencast, params: params, as: ScreencastResult.self)
            }
            store.commit { $0.apply(screencast: result) }
        } catch {
            fail(error)
        }
    }
}
