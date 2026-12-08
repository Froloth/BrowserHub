import TerminalUI

/// How a key moves the reader pane or its focus.
enum ReaderMotion: Sendable, Equatable {
    case lines(Int)
    /// A page is the pane height less one line, so one line of context stays in view.
    case pages(Int)
    case halfPages(Int)
    case top
    case bottom
    /// Move focus this many elements and scroll the pane to it.
    case focus(Int)
    /// `m`: fold the navigation back, or turn focus mode on or off.
    case toggleFocusMode
    /// `{` and `}`: the previous or next heading.
    case section(Int)
}

/// The reader pane scrolls by lines and pages on its own; `@eN` focus moves only with Tab and Shift-Tab.
extension BrowserTUIState {
    private static let readerKeys: [KeyEquivalent: ReaderMotion] = [
        .character("j"): .lines(1), .downArrow: .lines(1), .character("k"): .lines(-1), .upArrow: .lines(-1),
        .space: .pages(1), .pageDown: .pages(1), .pageUp: .pages(-1),
        .character("g"): .top, .home: .top, .character("G"): .bottom, .end: .bottom,
        .tab: .focus(1), .backtab: .focus(-1),
        .character("m"): .toggleFocusMode, .character("{"): .section(-1), .character("}"): .section(1)
    ]
    private static let shiftedReaderKeys: [KeyEquivalent: ReaderMotion] = [.space: .pages(-1), .tab: .focus(-1)]
    private static let controlReaderKeys: [KeyEquivalent: ReaderMotion] = [
        .character("d"): .halfPages(1), .character("u"): .halfPages(-1)
    ]

    /// The motion of a key in the reader view, or nil for a key the reader leaves to the scene.
    static func readerMotion(for press: TerminalUI.KeyPress) -> ReaderMotion? {
        switch press.modifiers {
        case []: readerKeys[press.key]
        case .shift: shiftedReaderKeys[press.key] ?? readerKeys[press.key]
        case .control: controlReaderKeys[press.key]
        default: nil
        }
    }

    /// The highest top line that still fills the pane.
    public var readerMaxScrollTop: Int {
        max(0, readerLineCount - max(1, readerViewportHeight))
    }

    /// Takes what the reader pane measured: its columns and the lines it shows at once.
    public mutating func setReaderViewport(width: Int, height: Int) {
        if width != readerViewportWidth {
            readerViewportWidth = width
            readerLineCount = readerRows(width: width).count
        }
        readerViewportHeight = max(1, height)
        readerScrollTop = min(readerScrollTop, readerMaxScrollTop)
    }

    /// Runs a reader key. Scrolling never clicks or opens an input.
    mutating func run(_ motion: ReaderMotion) -> TUIKeyOutcome {
        let page = max(1, readerViewportHeight - 1)
        let half = max(1, readerViewportHeight / 2)
        switch motion {
        case .lines(let count): scrollReader(by: count)
        case .pages(let count): scrollReader(by: count * page)
        case .halfPages(let count): scrollReader(by: count * half)
        case .top: scrollReaderTo(0)
        case .bottom: scrollReaderToBottom()
        case .focus(let offset): stepReaderFocus(offset)
        case .toggleFocusMode: toggleFocusMode()
        case .section(let offset): jumpSection(offset)
        }
        return .handled()
    }

    public mutating func scrollReader(by count: Int) {
        scrollReaderTo(readerScrollTop + count)
    }

    /// Puts line `top` at the top of the pane, kept so the pane stays full.
    public mutating func scrollReaderTo(_ top: Int) {
        readerScrollTop = min(max(0, top), readerMaxScrollTop)
        readerScrollRevision &+= 1
        readerSectionCursor = nil
    }

    public mutating func scrollReaderToBottom() {
        scrollReaderTo(readerMaxScrollTop)
    }

    /// Tab and Shift-Tab: the next or previous element, scrolled into view.
    mutating func stepReaderFocus(_ offset: Int) {
        focusedRowID = SemanticTree.focusID(from: focusedRowID, offset: offset, in: rows)
        if let number = ReaderLines.number(of: focusedRowID) {
            revealReaderLine { $0.refs.contains(number) }
        }
    }

    /// Scrolls the reader the least distance that shows the first line matching `isTarget`, and `below`
    /// lines after it. A line inside the folded navigation unfolds it first.
    mutating func revealReaderLine(below: Int = 0, where isTarget: (ReaderRow) -> Bool) {
        if focusMode, !chromeExpanded, !readerRows(width: readerViewportWidth).contains(where: isTarget),
           reader.rows(width: readerViewportWidth, focusMode: true, chromeExpanded: true).contains(where: isTarget) {
            chromeExpanded = true
            readerLineCount = readerRows(width: readerViewportWidth).count
        }
        guard let index = readerRows(width: readerViewportWidth).firstIndex(where: isTarget) else { return }
        let height = max(1, readerViewportHeight)
        if index < readerScrollTop {
            scrollReaderTo(index)
        } else if index + below >= readerScrollTop + height {
            scrollReaderTo(min(index, index + below - height + 1))
        }
    }
}
