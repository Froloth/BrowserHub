public import ABCore
public import ABProtocol
import TerminalUI

/// What the daemon side has to read again after an event.
public struct TUIRefresh: OptionSet, Sendable, Hashable {
    public var rawValue: UInt8

    public static let snapshot = Self(rawValue: 1 << 0)
    public static let tabs = Self(rawValue: 1 << 1)
    public static let lease = Self(rawValue: 1 << 2)
    /// The newest screencast frame, when the pixel view is on.
    public static let frame = Self(rawValue: 1 << 3)
    public static let page: Self = [.snapshot, .tabs, .frame]
    public static let everything: Self = [.snapshot, .tabs, .lease, .frame]

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }
}

/// What the daemon reports, applied to the state. Pure: every function only changes the value.
extension BrowserTUIState {
    static let lineLimit = 240

    // MARK: - Results

    public mutating func apply(snapshot: Snapshot) {
        let previous = rows
        let previousFocus = focusedRow
        let nextURL = TUIText.sanitized(snapshot.url)
        let navigated = Self.urlWithoutFragment(lastSnapshotURL) != Self.urlWithoutFragment(nextURL)
        rows = SemanticTree.rows(of: snapshot)
        reader = ReaderDocument(snapshot: snapshot)
        countReaderLines()
        url = nextURL
        lastSnapshotURL = nextURL
        title = TUIText.sanitized(snapshot.title)
        generation = snapshot.generation
        if navigated {
            resetForNavigation()
        } else {
            recoverFocus(previousFocus, previousRows: previous)
        }
        markPendingReaderImages()
        // The element an open input belongs to is gone with its page.
        if let ref = formPromptRef, !rows.contains(where: { $0.elementNumber == ref }) {
            cancelPrompt()
        }
        // Hints name the elements of the page they were made for.
        if prompt == .hint, rows != previous { cancelPrompt() }
        readerScrollTop = min(readerScrollTop, readerMaxScrollTop)
        refreshSearchMatches()
    }

    /// `url` without its `#fragment`: a jump to an anchor stays on the same page.
    public static func urlWithoutFragment(_ url: String) -> String {
        String(url.prefix { $0 != "#" })
    }

    /// The element an open input or select popover belongs to.
    var formPromptRef: Int? {
        switch prompt {
        case .editor(let editor): editor.ref
        case .select(let select): select.ref
        case .idle, .command, .search, .hint, .pixelInsert: nil
        }
    }

    /// Another page: focus, an open input or popover, the unfolded navigation, the reader scroll and the
    /// find-in-page query belong to the page that is gone.
    private mutating func resetForNavigation() {
        clearSearch()
        focusedRowID = nil
        readerScrollTop = 0
        readerSectionCursor = nil
        chromeExpanded = false
        toolsExpanded = false
        readerImages = [:]
        readerImageEpoch &+= 1
        countReaderLines()
        navigationEpoch &+= 1
        if formPromptRef != nil { cancelPrompt() }
    }

    /// The same page after a change. Focus stays on its element; when the page replaced the element with
    /// a new ref, it moves to the one element of the same role and name. The open input follows it.
    private mutating func recoverFocus(_ previousFocus: TreeRow?, previousRows: [TreeRow]) {
        if focusedRow?.elementNumber == nil {
            focusedRowID = Self.replacement(of: previousFocus, in: rows)?.id
        }
        guard case .editor(var editor) = prompt, !rows.contains(where: { $0.elementNumber == editor.ref }) else {
            return
        }
        let old = previousRows.first { $0.elementNumber == editor.ref }
        guard let number = Self.replacement(of: old, in: rows)?.elementNumber else { return }
        editor.ref = number
        prompt = .editor(editor)
    }

    /// The one element row of `rows` with the role and name of `row`, or nil when there is none or more.
    static func replacement(of row: TreeRow?, in rows: [TreeRow]) -> TreeRow? {
        guard let row, !row.role.isEmpty else { return nil }
        let matches = rows.filter { $0.elementNumber != nil && $0.role == row.role && $0.name == row.name }
        return matches.count == 1 ? matches.first : nil
    }

    /// The `/` query, its matches and the match jumped to last. They belong to one page of one tab.
    mutating func clearSearch() {
        searchQuery = ""
        searchMatches = []
        searchCursor = nil
    }

    /// Takes the tab list. Another active tab shows another page, even at the same URL, so its search is gone.
    public mutating func apply(tabs listed: [TabInfo]) {
        let previousActive = activeTab?.id
        tabs = listed.map { tab in
            TabInfo(
                id: tab.id, url: TUIText.sanitized(tab.url), title: TUIText.sanitized(tab.title),
                active: tab.active, opener: tab.opener)
        }
        if let previousActive, let active = activeTab?.id, active != previousActive {
            clearSearch()
        }
        if let active = activeTab, rows.isEmpty {
            url = active.url
            title = active.title
        }
    }

    public mutating func apply(control: ControlStatusResult) {
        lease = TUILease(
            state: control.state, isHeldHere: control.held ?? false,
            reason: (control.reasonText ?? control.reason).map(TUIText.sanitized), gate: control.gate)
        closeEditorWithoutLease()
    }

    /// Takes a screencast answer: the newest frame, or nothing when the stream is off or has no frame.
    public mutating func apply(screencast: ScreencastResult) {
        guard mode == .pixel, screencast.active else {
            pixel = nil
            return
        }
        guard var frame = PixelFrame(screencast) else { return }
        if graphics == .halfBlock {
            // The same picture keeps the pixels it was decoded into.
            if let pixel, pixel.showsSamePicture(as: frame), pixel.rgba != nil {
                frame.rgba = pixel.rgba
            } else {
                frame.decodePixels()
            }
        }
        if frame != pixel { pixel = frame }
    }

    /// Fills the console and network panes with what happened before the TUI opened.
    public mutating func seed(console entries: [ConsoleEntry], network records: [NetworkRecord]) {
        consoleLog = []
        networkLog = []
        for entry in entries { append(console: entry) }
        for record in records { append(network: record) }
    }

    /// Shows why something failed. A lost daemon or session becomes the disconnected banner.
    public mutating func apply(failure error: ABError) {
        isBusy = false
        status = "\(error.code.rawValue): \(TUIText.clipped(TUIText.sanitized(error.message), to: Self.lineLimit))"
        if error.code == .daemonUnreachable || error.code == .sessionNotFound || error.code == .browserCrashed {
            connection = .disconnected(TUIText.clipped(TUIText.sanitized(error.message), to: 80))
        }
    }

    private mutating func closeEditorWithoutLease() {
        guard !lease.isHeldHere else { return }
        switch prompt {
        case .editor, .pixelInsert, .select: cancelPrompt()
        case .idle, .command, .search, .hint: break
        }
    }

    // MARK: - Events

    /// Applies one session event and says what has to be read again because of it.
    public mutating func apply(event: SessionEvent) -> TUIRefresh {
        switch event.kind {
        case .consoleAdded:
            if let entry = event.console { append(console: entry) }
            return []
        case .networkRecorded:
            guard let record = event.network else { return [] }
            append(network: record)
            return isNewDocument(record, tab: event.tab ?? record.tab) ? .page : []
        case .controlRequested, .controlTaken, .controlReleased, .humanInput:
            return applyControl(event)
        case .sessionOpened, .sessionClosed, .sessionRelaunched:
            return applySession(event)
        case .tabOpened, .tabSwitched, .tabClosed, .navigated, .dialogOpened, .dialogClosed, .actionCompleted:
            return applyPage(event)
        }
    }

    /// True for a document of the active tab that finished loading at another URL than the page shown.
    /// That is how a navigation the page started on its own shows up: a form submit answered with a
    /// redirect, or `location.assign` after the action that caused it had already returned.
    func isNewDocument(_ record: NetworkRecord, tab: TabID?) -> Bool {
        guard record.resourceType == "Document", record.finished, record.errorText == nil,
            let status = record.status, (200..<300).contains(status)
        else { return false }
        if let tab, let active = activeTab?.id, tab != active { return false }
        return Self.urlWithoutFragment(TUIText.sanitized(record.url)) != Self.urlWithoutFragment(lastSnapshotURL)
    }

    private mutating func applyControl(_ event: SessionEvent) -> TUIRefresh {
        switch event.kind {
        case .controlRequested:
            let reason = event.text.map(TUIText.sanitized)
            lease = TUILease(state: .handoffRequested, isHeldHere: false, reason: reason, gate: event.gate)
            log(event, "⚠ human_required: \(reason ?? "a person was asked for")", tone: .warning)
            return .lease
        case .controlTaken:
            lease.state = .humanControl
            log(event, "a person took control", tone: .human)
            return .lease
        case .controlReleased:
            lease = TUILease()
            closeEditorWithoutLease()
            let moved = event.urlChanged == true ? "url changed" : "url unchanged"
            log(event, "control returned to the agent (\(moved))", tone: .human)
            return .everything
        default:
            log(event, event.text.map(TUIText.sanitized) ?? "human acted", tone: .human)
            return .page
        }
    }

    private mutating func applySession(_ event: SessionEvent) -> TUIRefresh {
        if let mode = event.headless { headless = mode }
        switch event.kind {
        case .sessionClosed:
            connection = .disconnected("the session was closed")
            log(event, "session closed", tone: .failure)
            return []
        case .sessionRelaunched:
            log(event, "session relaunched \(event.text.map(TUIText.sanitized) ?? "")")
            return .everything
        default:
            log(event, "session opened")
            return .everything
        }
    }

    private mutating func applyPage(_ event: SessionEvent) -> TUIRefresh {
        let tab = event.tab.map { " \($0.rawValue)" } ?? ""
        let url = event.url.map { " " + TUIText.sanitized($0) } ?? ""
        switch event.kind {
        case .navigated:
            if let target = event.url, event.tab == nil || event.tab == activeTab?.id {
                self.url = TUIText.sanitized(target)
            }
            log(event, "navigated\(tab)\(url)")
        case .actionCompleted:
            let command = event.text.map { TUIText.sanitized($0).replacing("page.", with: "") } ?? "action"
            log(event, "agent \(command)\(tab)")
        case .dialogOpened:
            log(event, "dialog opened: \(TUIText.sanitized(event.dialog?.message ?? event.text ?? ""))", tone: .warning)
        case .dialogClosed:
            log(event, "dialog closed")
        default:
            log(event, "\(Self.tabVerb(event.kind))\(tab)\(url)")
        }
        return .page
    }

    private static func tabVerb(_ kind: SessionEventKind) -> String {
        switch kind {
        case .tabOpened: "tab opened"
        case .tabSwitched: "tab switched"
        default: "tab closed"
        }
    }

    // MARK: - Log lines

    private mutating func log(_ event: SessionEvent, _ text: String, tone: TUITone = .normal) {
        let time = TUIText.clock(event.timestampMs, utcOffsetSeconds: utcOffsetSeconds)
        Self.append(TUILogLine(id: nextLogID(), text: "\(time) \(text)", tone: tone), to: &actionLog)
    }

    private mutating func append(console entry: ConsoleEntry) {
        let tone: TUITone = entry.level == .error ? .failure : entry.level == .warning ? .warning : .normal
        let text = "[\(entry.level.rawValue)] \(TUIText.sanitized(entry.text))"
        Self.append(TUILogLine(id: nextLogID(), text: text, tone: tone), to: &consoleLog)
    }

    private mutating func append(network record: NetworkRecord) {
        let status = record.status.map(String.init) ?? (record.errorText == nil ? "…" : "ERR")
        let failed = record.errorText != nil || (record.status ?? 0) >= 400
        let text = "\(TUIText.sanitized(record.method)) \(status) \(TUIText.sanitized(record.url))"
        Self.append(TUILogLine(id: nextLogID(), text: text, tone: failed ? .failure : .normal), to: &networkLog)
    }

    private func nextLogID() -> UInt64 {
        let newest = [actionLog.last?.id, consoleLog.last?.id, networkLog.last?.id].compactMap(\.self).max()
        return (newest ?? 0) + 1
    }

    private static func append(_ line: TUILogLine, to log: inout [TUILogLine]) {
        var kept = line
        kept.text = TUIText.clipped(line.text, to: lineLimit)
        log.append(kept)
        if log.count > logCapacity {
            log.removeFirst(log.count - logCapacity)
        }
    }
}
