import ABCore
import Synchronization
public import TerminalUI

/// Serializes commits, so a key press and a daemon event that arrive together cannot overwrite each other.
private let commitGate = Mutex<Void>(())

extension ObservableStore where State == BrowserTUIState {
    /// Runs `change` on a copy of the state and writes back only the members it changed, one key path
    /// at a time. A view that reads a member the change left alone is not evaluated again, which is
    /// what keeps one key press or one event from repainting the whole scene.
    @discardableResult
    public func commit<Result: Sendable>(_ change: (inout BrowserTUIState) -> Result) -> Result {
        commitGate.withLock { _ in apply(change) }
    }

    private func apply<Result>(_ change: (inout BrowserTUIState) -> Result) -> Result {
        let before = state
        var after = before
        let result = change(&after)
        write(\.connection, before, after)
        write(\.isBusy, before, after)
        write(\.headless, before, after)
        write(\.lease, before, after)
        write(\.tabs, before, after)
        write(\.url, before, after)
        write(\.title, before, after)
        write(\.generation, before, after)
        write(\.mode, before, after)
        write(\.lastTextMode, before, after)
        write(\.showsLogs, before, after)
        write(\.isStandalone, before, after)
        write(\.graphics, before, after)
        write(\.detectedGraphics, before, after)
        write(\.isShowingHelp, before, after)
        write(\.helpScrollTop, before, after)
        write(\.helpViewportHeight, before, after)
        write(\.rows, before, after)
        writeReader(before, after)
        write(\.focusedRowID, before, after)
        write(\.lastSnapshotURL, before, after)
        write(\.navigationEpoch, before, after)
        write(\.prompt, before, after)
        write(\.promptText, before, after)
        write(\.promptEdits, before, after)
        write(\.status, before, after)
        write(\.actionLog, before, after)
        write(\.consoleLog, before, after)
        write(\.networkLog, before, after)
        write(\.pixel, before, after)
        write(\.searchQuery, before, after)
        write(\.searchMatches, before, after)
        write(\.searchCursor, before, after)
        write(\.hints, before, after)
        write(\.pixelDragStart, before, after)
        write(\.pixelDragPoint, before, after)
        write(\.utcOffsetSeconds, before, after)
        write(\.searchTemplate, before, after)
        return result
    }

    /// The members of the reader view: its document, scroll, focus mode and image slots.
    private func writeReader(_ before: BrowserTUIState, _ after: BrowserTUIState) {
        write(\.reader, before, after)
        write(\.readerScrollTop, before, after)
        write(\.readerScrollRevision, before, after)
        write(\.readerViewportHeight, before, after)
        write(\.readerViewportWidth, before, after)
        write(\.readerLineCount, before, after)
        write(\.focusMode, before, after)
        write(\.chromeExpanded, before, after)
        write(\.toolsExpanded, before, after)
        write(\.readerSectionCursor, before, after)
        write(\.imageMode, before, after)
        write(\.readerImages, before, after)
        write(\.readerImageEpoch, before, after)
        write(\.readerSlotRows, before, after)
    }

    private func write<Member: Equatable & Sendable>(
        _ keyPath: any WritableKeyPath<BrowserTUIState, Member> & Sendable,
        _ before: BrowserTUIState,
        _ after: BrowserTUIState
    ) {
        let next = after[keyPath: keyPath]
        if before[keyPath: keyPath] != next {
            self[keyPath] = next
        }
    }
}

/// Turns what the person does into state changes and intents. Shared by every view of the scene.
struct TUIInput: Sendable {
    let store: ObservableStore<BrowserTUIState>
    let driver: BrowserTUIDriver
    let exit: ExitTerminalAction
    var redraw = RedrawTerminalAction()

    func key(_ press: TerminalUI.KeyPress) -> TerminalUI.KeyPress.Result {
        let outcome = store.commit { $0.handle(press) }
        send(outcome.intents)
        return outcome.result
    }

    func submit() {
        send(store.commit { $0.submitPrompt() })
    }

    /// A click on the address in the URL bar.
    func openAddressBar() {
        store.commit { $0.openAddressBar() }
    }

    /// A click on the focus-mode fold line.
    func toggleChrome() {
        store.commit { $0.toggleChrome() }
    }

    /// A click on the fold line of the page tools.
    func toggleTools() {
        store.commit { $0.toggleTools() }
    }

    /// A click on a row: the first one moves focus there, a click on the focused row activates it.
    func point(atRow rowID: String) {
        send(
            store.commit { state in
                guard state.focusedRowID == rowID else {
                    state.focusedRowID = rowID
                    return []
                }
                return state.activate(rowID: rowID)
            })
    }

    func request(_ intent: BrowserTUIIntent) {
        send(store.commit { $0.admit(intent) })
    }

    /// A mouse event over the pixel picture. True when it landed on the picture.
    func pixelMouse(_ event: MouseEvent, imageRect: TerminalRect) -> Bool {
        send(store.commit { $0.handlePixelMouse(event, imageRect: imageRect) })
        return imageRect.contains(event.location)
    }

    private func send(_ intents: [BrowserTUIIntent]) {
        for intent in intents {
            switch intent {
            case .quit: exit()
            case .redraw: redraw()
            default: driver.dispatch(intent)
            }
        }
    }
}

/// The browser TUI: session and tab bar, URL bar, banner, the page as a semantic tree or as pixels
/// beside the logs, and the prompt line.
///
/// The view holds no connection. It reads an `ObservableStore`, sends intents to a `BrowserTUIDriver`,
/// and runs the driver's `watch` in a task for as long as it is on screen, so the scene is at rest
/// whenever the session is.
public struct BrowserTUIView: View {
    let store: ObservableStore<BrowserTUIState>
    let driver: BrowserTUIDriver
    @Environment(\.exitTerminal) private var exitTerminal
    @Environment(\.redrawTerminal) private var redrawTerminal
    @FocusState private var focus: TUIFocusField?

    public init(store: ObservableStore<BrowserTUIState>, driver: BrowserTUIDriver = .inert) {
        self.store = store
        self.driver = driver
    }

    public var body: some View {
        let input = TUIInput(store: store, driver: driver, exit: exitTerminal, redraw: redrawTerminal)
        let watch = driver.watch
        return VStack(alignment: .leading, spacing: 0) {
            HeaderBar(store: store, input: input)
            URLBar(store: store, input: input)
            BannerBar(store: store)
            if store.isShowingHelp {
                HelpOverlayView(store: store)
            } else {
                MainPanes(store: store, input: input)
            }
            PromptBar(store: store, input: input, focus: $focus)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onKeyPress { press in input.key(press) }
        .task(id: store.session) { await watch() }
    }
}

/// The page pane and, in the text views, the logs beside it.
public struct MainPanes: View {
    /// Narrower than this, the page takes the whole width, even when the logs are asked for.
    public static let minimumWidthForLogs = 64
    /// From this width on the logs are shown at launch. Narrower, they start hidden and `l` shows them.
    public static let defaultAutoShowLogsWidth = 100

    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    public var body: some View {
        let state = store
        let actions = input
        let mode = store.mode
        let showsLogs = store.showsLogs
        return GeometryReader { proxy in
            if mode == .pixel {
                PixelPane(store: state, input: actions)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    TextPagePane(mode: mode, store: state, input: actions)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if showsLogs, proxy.size.width >= Self.minimumWidthForLogs {
                        LogColumn(store: state)
                            .frame(width: Self.logWidth(in: proxy.size.width), alignment: .topLeading)
                    }
                }
            }
        }
    }

    /// Whether the logs start shown in a terminal `width` columns wide. `--hide-logs` always hides them,
    /// and so does a standalone browser, which has no agent whose actions to follow; `l` shows them.
    public static func defaultShowsLogs(forWidth width: Int, hideLogsFlag: Bool, isStandalone: Bool = false) -> Bool {
        !hideLogsFlag && !isStandalone && width >= defaultAutoShowLogsWidth
    }

    /// Two fifths of the width, between 24 and 44 columns.
    static func logWidth(in width: Int) -> Int {
        min(44, max(24, width * 2 / 5))
    }
}

/// The page as text: the semantic tree, or the reader.
struct TextPagePane: View {
    let mode: BrowserTUIMode
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        if mode == .reader {
            ReaderPane(store: store, input: input)
        } else {
            SemanticTreePane(store: store, input: input)
        }
    }
}

/// The colors of the tones.
extension TUITone {
    var color: Color {
        switch self {
        case .normal: .default
        case .human: TUITheme.accent
        case .warning: TUITheme.warning
        case .failure: TUITheme.danger
        }
    }
}

/// A label that runs an action when it is clicked. It takes no keyboard focus, so the keyboard stays
/// with the tree and the prompt.
struct ClickLabel: View {
    let text: Text
    let action: @Sendable () -> Void

    var body: some View {
        let run = action
        return text.onMouseEvent { event, _ in
            guard event.kind == .down, event.button == .left else { return false }
            run()
            return true
        }
    }
}
