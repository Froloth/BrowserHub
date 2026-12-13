public import ABCore
import ABProtocol
public import TerminalUI

/// What the main pane shows: the semantic `@eN` tree, the page as readable text, or the page as pixels.
public enum BrowserTUIMode: String, Sendable, Equatable, CaseIterable {
    case semantic
    case reader
    case pixel

    /// The view `tui` starts in without `--mode`. Watching a running session shows its tree; a person who
    /// takes control, starts a browser of their own or opens a URL reads the page.
    public static func defaultMode(hasURL: Bool, sessionExists: Bool, takeover: Bool, headed: Bool) -> Self {
        hasURL || !sessionExists || takeover || headed ? .reader : .semantic
    }
}

/// Whether the TUI has the daemon and the session.
public enum TUIConnection: Sendable, Equatable {
    /// The first load is under way.
    case connecting
    case connected
    /// The daemon or the session is gone. The text says why.
    case disconnected(String)
}

/// Who controls the session, as this TUI sees it.
public struct TUILease: Sendable, Equatable {
    public var state: ControlStateName
    /// True when the person at this TUI holds the lease.
    public var isHeldHere: Bool
    /// Why a person was asked for, such as `gateDetected: captcha`.
    public var reason: String?
    public var gate: GateInfo?

    public init(
        state: ControlStateName = .agentControl, isHeldHere: Bool = false, reason: String? = nil, gate: GateInfo? = nil
    ) {
        self.state = state
        self.isHeldHere = isHeldHere
        self.reason = reason
        self.gate = gate
    }
}

/// How a line is colored.
public enum TUITone: Sendable, Equatable {
    case normal
    case human
    case warning
    case failure
}

/// One line of the action, console or network pane.
public struct TUILogLine: Sendable, Equatable, Identifiable {
    public var id: UInt64
    public var text: String
    public var tone: TUITone

    public init(id: UInt64, text: String, tone: TUITone = .normal) {
        self.id = id
        self.text = text
        self.tone = tone
    }
}

/// What the line at the bottom is for.
public enum TUIPrompt: Sendable, Equatable {
    /// Key hints and the status text.
    case idle
    /// The `:` command line.
    case command
    /// The input for one element. A protected element is edited masked.
    case editor(TUIEditor)
    /// The `/` find-in-page field.
    case search
    /// Link hints are shown; the typed letters pick one. They stay in `promptText`.
    case hint
    /// Every key goes straight to the page. Nothing typed is kept in the state.
    case pixelInsert
    /// The inline popover of a select is open beneath its element.
    case select(TUISelectPrompt)
}

/// The open popover of a select: its options and the one under the cursor.
public struct TUISelectPrompt: Sendable, Equatable {
    /// Option rows the popover shows at most; the rest scroll into view with the cursor.
    public static let visibleOptions = 5

    public var ref: Int
    public var label: String
    public var options: [TUISelectOption]
    public var cursor: Int

    public init(ref: Int, label: String, options: [TUISelectOption], cursor: Int = 0) {
        self.ref = ref
        self.label = label
        self.options = options
        self.cursor = cursor
    }
}

/// The letters that pick one element while link hints are shown.
public struct TUIHint: Sendable, Equatable {
    public var code: String
    public var ref: Int

    public init(code: String, ref: Int) {
        self.code = code
        self.ref = ref
    }
}

/// The input that is open for one element.
public struct TUIEditor: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// Replace the content of the element.
        case fill
        /// Type key by key into the element.
        case type
    }

    public var ref: Int
    public var label: String
    public var kind: Kind
    /// True for a password field: the text is shown as bullets and never echoed.
    public var isSecure: Bool
    /// The role of the element, such as `searchbox`. Empty when it is not known.
    public var role: String
    /// True for a textarea: Return adds a line, Control-Return sends the text.
    public var isMultiline: Bool

    public init(
        ref: Int, label: String, kind: Kind, isSecure: Bool, role: String = "", isMultiline: Bool = false
    ) {
        self.ref = ref
        self.label = label
        self.kind = kind
        self.isSecure = isSecure
        self.role = role
        self.isMultiline = isMultiline
    }

    /// True when Return alone also submits the form: a search box that is not protected.
    public var submitsOnReturn: Bool {
        !isSecure && role.lowercased() == "searchbox"
    }
}

/// The fields of the scene that take keyboard focus.
public enum TUIFocusField: Hashable, Sendable {
    case command
    case editor
    case search
}

/// The line above the panes that says what needs attention.
public struct TUIBanner: Sendable, Equatable {
    public var text: String
    public var tone: TUITone

    public init(text: String, tone: TUITone) {
        self.text = text
        self.tone = tone
    }
}

/// Everything the browser TUI shows. A pure value: the views read it from an `ObservableStore`, the
/// command that owns the daemon connection writes what the daemon reports, and key presses change it
/// through the functions in `BrowserTUIState+Input`.
public struct BrowserTUIState: Sendable, Equatable {
    /// Lines kept per log pane.
    public static let logCapacity = 200

    public var session: SessionID
    public var connection = TUIConnection.connecting
    /// True while a snapshot or an action is under way.
    public var isBusy = false
    public var headless: Bool?
    public var lease = TUILease()
    public var tabs: [TabInfo] = []
    public var url = ""
    public var title = ""
    public var generation = 0
    public var mode = BrowserTUIMode.semantic
    /// The text mode `p` returns to from the pixel view.
    public var lastTextMode = BrowserTUIMode.semantic
    /// True while the action, console and network logs are shown beside the page.
    public var showsLogs = true
    /// True when `tui` started the session for a person browsing on their own, with no agent attached:
    /// the logs then start hidden and holding the lease needs no banner.
    public var isStandalone = false
    /// How pixel frames are drawn: the Kitty graphics protocol, or truecolor half blocks.
    public var graphics = TerminalGraphicsProtocol.kitty
    /// What the terminal looked able to draw at launch. `:graphics kitty` asks for `--force` when this is
    /// `.halfBlock`, since Kitty images then may draw nothing at all.
    public var detectedGraphics = TerminalGraphicsProtocol.kitty
    /// True while the overlay that lists every key and command covers the panes.
    public var isShowingHelp = false
    /// The help line shown at the top of the overlay.
    public var helpScrollTop = 0
    /// The lines the help overlay shows at once, as the overlay last reported.
    public var helpViewportHeight = 20
    public var rows: [TreeRow] = []
    /// The page as readable blocks, for the reader view.
    public var reader = ReaderDocument()
    /// The row keyboard focus is on. Only rows with an element ref take focus.
    public var focusedRowID: String?
    /// The URL of the last snapshot applied, used to tell a navigation from a mutation of the same page.
    public var lastSnapshotURL = ""
    /// Counts the snapshots that showed another page. The panes scroll back to the top when it changes.
    public var navigationEpoch: UInt64 = 0
    /// The reader line shown at the top of the reader pane.
    public var readerScrollTop = 0
    /// Counts the requests to scroll the reader pane to `readerScrollTop`, so the same top can be asked
    /// for again after focus moved the pane.
    public var readerScrollRevision: UInt64 = 0
    /// The lines the reader pane shows at once, as the pane last reported.
    public var readerViewportHeight = 20
    /// The columns of the reader pane, as the pane last reported.
    public var readerViewportWidth = 80
    /// The lines of the reader document at `readerViewportWidth`.
    public var readerLineCount = 0
    /// True while the reader folds the navigation before the main content into one line.
    public var focusMode = true
    /// True while the folded navigation of focus mode is shown again.
    public var chromeExpanded = false
    /// True while the folded page tools of focus mode, between the title and the text, are shown again.
    public var toolsExpanded = false
    /// The section `{` and `}` jumped to last. Nil once the reader scrolled another way.
    public var readerSectionCursor: Int?
    /// How the reader draws images: in 8-line slots, or as one line of alt text.
    public var imageMode = ReaderImageMode.auto
    /// The picture of each reader image slot, by image number. Cleared when another page is shown.
    public var readerImages: [Int: ReaderImageLoadState] = [:]
    /// Counts the pages the reader images belonged to, so pictures of a page that is gone are dropped.
    public var readerImageEpoch = 0
    /// The reader lines that are image slots, at `readerViewportWidth`, for the scroll range.
    public var readerSlotRows: [Int] = []
    public var prompt = TUIPrompt.idle
    /// The text of the open prompt. While a protected element is edited this is a secret: it is bound
    /// to a `SecureField`, handed over inside `Redacted`, and cleared when the prompt closes.
    public var promptText = ""
    /// Counts the edits of `promptText` that did not come from its field. The field is made anew for
    /// each, so its cursor is at the end of the text again.
    public var promptEdits = 0
    /// One line of feedback: what the last action did, or why it could not run.
    public var status = ""
    public var actionLog: [TUILogLine] = []
    public var consoleLog: [TUILogLine] = []
    public var networkLog: [TUILogLine] = []
    public var pixel: PixelFrame?
    /// The last text searched for with `/`. Kept when the matches go stale, so `n` searches again.
    public var searchQuery = ""
    /// The rows (semantic view) or blocks (reader view) that match `searchQuery`, in document order.
    public var searchMatches: [String] = []
    /// The match the view jumped to last.
    public var searchCursor: String?
    /// The link hints still matching what was typed, while `prompt` is `.hint`.
    public var hints: [TUIHint] = []
    /// Where the left button went down on the pixel view, while it is held.
    public var pixelDragStart: TerminalPoint?
    /// The viewport point the page last heard of while the left button is held: the press, or its last move.
    public var pixelDragPoint: ViewportPoint?
    /// Seconds east of UTC used to print event times.
    public var utcOffsetSeconds = 0
    /// Where `o` and `:open` send text that is no address. `%s` stands for the query.
    public var searchTemplate = OmniboxResolver.defaultSearchTemplate

    public init(session: SessionID) {
        self.session = session
    }

    /// The row with keyboard focus, when it is still in the tree.
    public var focusedRow: TreeRow? {
        guard let focusedRowID else { return nil }
        return rows.first { $0.id == focusedRowID }
    }

    /// The active tab, or nil before the first tab list arrived.
    public var activeTab: TabInfo? {
        tabs.first(where: \.active)
    }

    /// The banner above the panes, most urgent first. Nil when there is nothing to say.
    public var banner: TUIBanner? {
        Self.banner(connection: connection, lease: lease, isStandalone: isStandalone)
    }

    /// The banner for a connection and a lease. A person browsing on their own (`isStandalone`) who holds
    /// the lease sees no banner: there is no agent to hand control back to. A request for a person, a gate,
    /// another holder or a lost connection still shows.
    public static func banner(connection: TUIConnection, lease: TUILease, isStandalone: Bool = false) -> TUIBanner? {
        if case .disconnected(let reason) = connection {
            return TUIBanner(text: "disconnected: \(reason) · r retries, q quits", tone: .failure)
        }
        switch lease.state {
        case .handoffRequested:
            let why = lease.gate.map { "\($0.kind.rawValue) gate" } ?? lease.reason ?? "a person was asked for"
            return TUIBanner(text: "human_required: \(why) · press t to take over", tone: .warning)
        case .humanControl where lease.isHeldHere:
            if isStandalone, connection == .connected, lease.gate == nil { return nil }
            return TUIBanner(text: "HUMAN CONTROL: you drive this session · h hands back", tone: .human)
        case .humanControl:
            return TUIBanner(text: "another person controls this session", tone: .warning)
        case .agentControl:
            return nil
        }
    }
}

/// Cleaning of text that comes from a page or from the daemon before it reaches a terminal cell.
public enum TUIText {
    /// Replaces control characters with spaces, so page content cannot drive the terminal or break a line.
    public static func sanitized(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            result.append(scalar.properties.generalCategory == .control ? " " : scalar)
        }
        return String(result)
    }

    /// `text` cut to `limit` characters, the last one an ellipsis.
    public static func clipped(_ text: String, to limit: Int) -> String {
        guard limit > 0, text.count > limit else { return text }
        return String(text.prefix(max(1, limit - 1))) + "…"
    }

    /// `HH:MM:SS` of a time in milliseconds since 1970, `offset` seconds east of UTC.
    public static func clock(_ timestampMs: Int64, utcOffsetSeconds offset: Int) -> String {
        let day: Int64 = 86_400
        let seconds = Int(((timestampMs / 1000 + Int64(offset)) % day + day) % day)
        let parts = [seconds / 3600, seconds / 60 % 60, seconds % 60]
        return parts.map { $0 < 10 ? "0\($0)" : "\($0)" }.joined(separator: ":")
    }
}
