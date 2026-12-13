public import ABCore
public import ABProtocol
public import TerminalUI

/// The daemon requests the TUI makes, built as pure values.
public enum TUIRequests {
    /// The size of the tree the TUI asks for. Passing a budget also keeps the TUI's snapshots from
    /// replacing the baseline of an agent's `snapshot --diff`: only a snapshot without limits does that.
    public static let snapshotTokenBudget = 50_000
    /// Lines of console and network history read when the TUI opens.
    public static let historyLimit = 100

    public static func snapshot(session: SessionID) -> PageSnapshotParams {
        PageSnapshotParams(session: session, mode: .interactive, maxTokens: snapshotTokenBudget)
    }

    /// The snapshot a view reads: the whole tree with its text for the reader, the interactive tree
    /// otherwise. Both carry the budget, so neither replaces an agent's diff baseline.
    public static func snapshot(session: SessionID, mode: BrowserTUIMode) -> PageSnapshotParams {
        PageSnapshotParams(
            session: session, mode: mode == .reader ? .full : .interactive, maxTokens: snapshotTokenBudget)
    }

    /// Starts the screencast with frames no larger than a pane of `cells` can show.
    public static func screencastStart(
        session: SessionID, cells: TerminalSize, graphics: TerminalGraphicsProtocol = .kitty
    ) -> ScreencastParams {
        let limits = PixelGeometry.frameLimits(for: cells, graphics: graphics)
        var params = ScreencastParams(session: session, action: .start)
        params.maxWidth = limits.width
        params.maxHeight = limits.height
        return params
    }
}

/// What one round of reads brought back. A read that failed ends the round; what came before it counts.
public struct TUIReading: Sendable {
    public var control: ControlStatusResult?
    public var tabs: [TabInfo]?
    public var snapshot: Snapshot?
    public var frame: ScreencastResult?
    public var failure: ABError?

    public init() {}
}

extension BrowserTUIState {
    /// Takes a round of reads and ends the busy mark. The failure comes last, so its line stays in view.
    public mutating func apply(reading: TUIReading) {
        if let control = reading.control { apply(control: control) }
        if let tabs = reading.tabs { apply(tabs: tabs) }
        if let snapshot = reading.snapshot { apply(snapshot: snapshot) }
        if let frame = reading.frame { apply(screencast: frame) }
        isBusy = false
        if let failure = reading.failure { apply(failure: failure) }
    }
}

extension BrowserTUIIntent {
    /// The `control.humanInput` request of this intent. Nil for an intent that is no action on the page.
    public func humanInput(session: SessionID, owner: ControlOwner) -> HumanInputParams? {
        var params = HumanInputParams(session: session, owner: owner, action: .reload)
        switch self {
        case .click(let ref):
            params.action = .click
            params.target = .elementRef(ref)
        case let .fill(ref, text):
            params.action = .fill
            params.target = .elementRef(ref)
            params.text = text
        case let .type(ref, text):
            params.action = .type
            params.target = .elementRef(ref)
            params.text = text
        case let .press(key, ref):
            params.action = .press
            params.key = key
            params.target = ref.map { .elementRef($0) }
        case .navigate(let url):
            params.action = .navigate
            params.url = url
        case .switchTab(let tab):
            params.action = .tabSwitch
            params.tab = tab
        case .insertText(let text):
            params.action = .insertText
            params.text = text
        default:
            return pointerOrHistoryInput(params)
        }
        return params
    }

    private func pointerOrHistoryInput(_ base: HumanInputParams) -> HumanInputParams? {
        var params = base
        switch self {
        case let .pointerClick(x, y):
            params.action = .mouseClick
            params.x = x
            params.y = y
        case let .pointerScroll(x, y, deltaY):
            params.action = .mouseScroll
            params.x = x
            params.y = y
            params.deltaY = deltaY
        case let .pointerButtonClick(x, y, button):
            params.action = .mouseClick
            params.x = x
            params.y = y
            params.button = button
        case let .pointerDrag(from, end):
            params.action = .mouseDrag
            params.x = from.x
            params.y = from.y
            params.toX = end.x
            params.toY = end.y
        case .back:
            params.action = .back
        case .forward:
            params.action = .forward
        case .reload:
            params.action = .reload
        default:
            return tabInput(params)
        }
        return params
    }

    /// `tabNew` and `tabClose`, what the tab bar of a person asks for, and `select` of an inline popover.
    private func tabInput(_ base: HumanInputParams) -> HumanInputParams? {
        var params = base
        switch self {
        case let .select(ref, values):
            params.action = .select
            params.target = .elementRef(ref)
            params.values = values
        case .newTab(let url):
            params.action = .tabNew
            params.url = url
        case .closeTab(let tab):
            params.action = .tabClose
            params.tab = tab
        default:
            return heldPointerInput(params)
        }
        return params
    }

    /// The press, the moves and the release of a held left button.
    private func heldPointerInput(_ base: HumanInputParams) -> HumanInputParams? {
        var params = base
        switch self {
        case let .pointerDown(x, y):
            (params.action, params.x, params.y) = (.mouseDown, x, y)
        case let .pointerDragMove(x, y):
            (params.action, params.x, params.y) = (.mouseDragMove, x, y)
        case let .pointerUp(x, y, _):
            (params.action, params.x, params.y) = (.mouseUp, x, y)
        default:
            return nil
        }
        return params
    }
}
