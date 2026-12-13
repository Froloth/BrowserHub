import ABClient
import ABCore
import ABProtocol
import ABTUI
import Synchronization
import TerminalDriver
import TerminalUI

/// What `tui` was asked to start with, checked before the daemon is reached.
struct TUILaunch: Sendable {
    var url: PageURL?
    var mode: BrowserTUIMode?
    var graphics = TerminalGraphicsProtocol.kitty
    var takeover = false
    var headed = false
    var showsLogs = true
    /// Where `o` and `:open` send a query, from `BROWSERHUB_SEARCH_URL`.
    var searchTemplate = OmniboxResolver.defaultSearchTemplate
}

extension TUICommand {
    /// The URL, view and image protocol of the command line, validated.
    func launchOptions(environment: [String: String]) throws(ABError) -> TUILaunch {
        var launch = TUILaunch(takeover: takeover, headed: headed, showsLogs: !hideLogs)
        if let url {
            guard let parsed = TUICommandLine.pageURL(url) else {
                throw ABError(
                    .invalidArguments, "not an http, https or about:blank URL: \(TUIText.clipped(url, to: 80))",
                    hint: "for example `browserctl tui example.com`")
            }
            launch.url = parsed
        }
        if let mode {
            guard let parsed = BrowserTUIMode(rawValue: mode.lowercased()) else {
                throw ABError(.invalidArguments, "invalid mode \(mode)", hint: "use semantic, reader, or pixel")
            }
            launch.mode = parsed
        }
        launch.graphics = try Self.graphicsProtocol(graphics, environment: environment)
        launch.searchTemplate = try OmniboxResolver.searchTemplate(environment: environment)
        return launch
    }

    /// `auto` asks the terminal's environment: Kitty and Ghostty draw images, every other terminal half blocks.
    static func graphicsProtocol(
        _ raw: String?, environment: [String: String]
    ) throws(ABError) -> TerminalGraphicsProtocol {
        switch raw?.lowercased() {
        case nil, "auto":
            return TerminalCapabilities.detectGraphics(environment: environment)
        case "kitty":
            return .kitty
        case "half-block", "halfblock":
            return .halfBlock
        case let other?:
            throw ABError(.invalidArguments, "invalid graphics \(other)", hint: "use auto, kitty, or half-block")
        }
    }
}

// MARK: - Bootstrap

extension TUISessionController {
    /// Attaches to the session, or starts a browser of the person's own.
    ///
    /// Without a URL, a running session is watched as it is, and taken over only when asked. With a URL,
    /// or when there is no daemon or no session, the daemon and the session are started, the page is
    /// opened, and this TUI takes control, so quitting hands it back.
    func bootstrap(_ launch: TUILaunch) async throws(ABError) {
        var exists = true
        do {
            try await checkSession()
        } catch {
            guard error.code == .sessionNotFound || error.code == .daemonUnreachable else { throw error }
            exists = false
        }
        guard launch.url != nil || !exists else {
            let textMode = BrowserTUIMode.defaultMode(
                hasURL: false, sessionExists: true, takeover: launch.takeover, headed: launch.headed)
            let mode = launch.mode ?? textMode
            store.commit { state in
                state.mode = mode
                state.lastTextMode = mode == .pixel ? textMode : mode
            }
            if launch.takeover || launch.headed { try await takeControl(headed: launch.headed) }
            return
        }
        try await startOwnBrowser(launch, sessionExists: exists)
    }

    private func startOwnBrowser(_ launch: TUILaunch, sessionExists: Bool) async throws(ABError) {
        let policy = try PolicyConfig.fromEnvironment(context.environment)
        _ = try PolicyEngine(policy)
        // Under the standalone launcher (chromium by default) a TUI that starts the session opens the same
        // per-session profile the chromium backend would, so the agent's later calls find the same storage.
        var profile: ProfileName?
        if context.environment["BROWSERHUB_DEFAULT_BACKEND"] == "chromium",
            case .named(let name) = ProfileChoice.sessionDefault(session.rawValue) {
            profile = try ProfileName(name)
        }
        let opening = SessionOpenParams(
            session: session, profile: profile, policy: policy, headless: launch.headed ? false : nil)
        let page = launch.url.map { PageOpenParams(session: session, url: $0) }
        let lease = ControlTakeoverParams(session: session, owner: owner, headed: launch.headed ? true : nil)
        let result = try await context.daemon(autoStart: true) { connection throws(ABError) in
            if !sessionExists {
                _ = try await connection.call(.sessionOpen, params: opening, as: SessionOpenResult.self)
            }
            if let page {
                do throws(ABError) {
                    _ = try await connection.call(.pageOpen, params: page, as: PageNavigationResult.self)
                } catch {
                    // A gate paused the agent on that page; the person is about to take over anyway.
                    guard error.code == .humanRequired else { throw error }
                }
            }
            return try await connection.call(.controlTakeover, params: lease, as: ControlTakeoverResult.self)
        }
        tookControl.withLock { $0 = true }
        let textMode = BrowserTUIMode.defaultMode(
            hasURL: launch.url != nil, sessionExists: sessionExists, takeover: launch.takeover, headed: launch.headed)
        let mode = launch.mode ?? textMode
        store.commit { state in
            state.mode = mode
            state.lastTextMode = mode == .pixel ? textMode : mode
            state.headless = result.headless
            state.lease = TUILease(state: .humanControl, isHeldHere: true)
            // A session this TUI started has no agent attached: the person browses on their own.
            state.isStandalone = !sessionExists
            if launch.url == nil { state.status = "press o to open a URL · : for commands" }
        }
    }

    private func takeControl(headed: Bool) async throws(ABError) {
        let params = ControlTakeoverParams(session: session, owner: owner, headed: headed ? true : nil)
        let result = try await call { connection throws(ABError) in
            try await connection.call(.controlTakeover, params: params, as: ControlTakeoverResult.self)
        }
        tookControl.withLock { $0 = true }
        store.commit { state in
            state.headless = result.headless
            state.lease = TUILease(state: .humanControl, isHeldHere: true)
            state.status = "you have control · h hands back"
        }
    }
}

// MARK: - Intents

extension TUISessionController {
    func perform(_ intent: BrowserTUIIntent, typedIntoPage: Bool) async {
        switch intent {
        case .refresh:
            await reload()
        case .takeover:
            await takeover()
        case .handback:
            await handback()
        case .setMode(.semantic), .setMode(.reader):
            await screencast(ScreencastParams(session: session, action: .stop))
            await refresh([.snapshot, .tabs])
        case let .pixelViewport(cols, rows):
            let cells = TerminalSize(width: cols, height: rows)
            pixelCells.withLock { $0 = cells }
            await startScreencast(cells: cells)
        case .setGraphics:
            if store.state.mode == .pixel, let cells = pixelCells.withLock({ $0 }) {
                await startScreencast(cells: cells)
            }
        case .loadReaderImages:
            await loadReaderImages()
        case .setMode(.pixel), .redraw, .quit:
            // The pixel pane asks for the stream once it knows its size; quitting and repainting are the
            // view's.
            break
        default:
            // Page actions and the tab actions `newTab` and `closeTab` go through `control.humanInput`:
            // the daemon holds `tab.new` and `tab.close` back while a person has the lease.
            await act(intent, typedIntoPage: typedIntoPage)
        }
    }

    private func startScreencast(cells: TerminalSize) async {
        let graphics = store.state.graphics
        await screencast(TUIRequests.screencastStart(session: session, cells: cells, graphics: graphics))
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
    /// A key sent from pixel insert mode reads nothing back and leaves the status line alone: the
    /// event it causes shows on the page.
    private func act(_ intent: BrowserTUIIntent, typedIntoPage: Bool) async {
        guard let params = intent.humanInput(session: session, owner: owner) else { return }
        store.commit { $0.isBusy = true }
        do {
            let result = try await call { connection throws(ABError) in
                try await connection.call(.controlHumanInput, params: params, as: HumanInputResult.self)
            }
            let status = intent.status(forReply: result.summary)
            store.commit { $0.finishHumanInput(summary: status, typedIntoPage: typedIntoPage) }
        } catch {
            fail(error)
            return
        }
        if Self.isKeystroke(intent), store.state.mode == .pixel { return }
        // Between a press and its release the page is the same document: only the picture is read again.
        await refresh(intent.isMidPress ? .frame : .page)
    }

    private static func isKeystroke(_ intent: BrowserTUIIntent) -> Bool {
        switch intent {
        case .press(_, nil), .insertText: true
        default: false
        }
    }

    func screencast(_ params: ScreencastParams) async {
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
