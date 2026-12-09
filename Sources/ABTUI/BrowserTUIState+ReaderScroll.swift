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
    /// `s`: the site search box of the page.
    case siteSearch
}

/// The reader pane scrolls by lines and pages on its own; `@eN` focus moves only with Tab and Shift-Tab.
extension BrowserTUIState {
    private static let readerKeys: [KeyEquivalent: ReaderMotion] = [
        .character("j"): .lines(1), .downArrow: .lines(1), .character("k"): .lines(-1), .upArrow: .lines(-1),
        .space: .pages(1), .pageDown: .pages(1), .pageUp: .pages(-1),
        .character("g"): .top, .home: .top, .character("G"): .bottom, .end: .bottom,
        .tab: .focus(1), .backtab: .focus(-1),
        .character("m"): .toggleFocusMode, .character("{"): .section(-1), .character("}"): .section(1),
        .character("s"): .siteSearch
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

    /// The highest top line that still fills the pane, or with image slots, that still shows the last line.
    public var readerMaxScrollTop: Int {
        guard !readerSlotRows.isEmpty else { return max(0, readerLineCount - max(1, readerViewportHeight)) }
        var heights = Array(repeating: 1, count: readerLineCount)
        for index in readerSlotRows where heights.indices.contains(index) {
            heights[index] = ReaderImageSlot.reservedRows
        }
        return ReaderDocument.maxScrollTop(heights: heights, viewportHeight: readerViewportHeight)
    }

    /// Counts the reader lines at the width of the pane, and notes which of them are image slots.
    mutating func countReaderLines() {
        let rows = readerRows(width: readerViewportWidth)
        readerLineCount = rows.count
        readerSlotRows = rows.indices.filter { rows[$0].imageSlot != nil }
    }

    /// Takes what the reader pane measured: its columns and the lines it shows at once.
    public mutating func setReaderViewport(width: Int, height: Int) {
        if width != readerViewportWidth {
            readerViewportWidth = width
            countReaderLines()
        }
        readerViewportHeight = max(1, height)
        readerScrollTop = min(readerScrollTop, readerMaxScrollTop)
    }

    /// Runs a reader key. Scrolling never clicks; only `s` opens the input of the site search.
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
        case .siteSearch: return .handled(focusSiteSearch())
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

    /// Takes the top line the reader list scrolled to on its own, as the wheel scrolls it. The list is
    /// already there, so the scroll revision stays as it is: asking the list to scroll would only echo.
    public mutating func syncReaderScrollTop(_ top: Int) {
        let clamped = min(max(0, top), readerMaxScrollTop)
        guard clamped != readerScrollTop else { return }
        // At the bottom the list reports the line it shows the end of, above the top line: no move.
        if readerScrollTop == readerMaxScrollTop, clamped == readerBottomListTop { return }
        readerScrollTop = clamped
        readerSectionCursor = nil
    }

    /// The line the reader list reports at the bottom of the page. It reports the first line it shows any
    /// part of, so when the lines from `readerMaxScrollTop` on leave room above them, it is the line before.
    var readerBottomListTop: Int {
        let top = readerMaxScrollTop
        let lines = (top..<max(top, readerLineCount)).reduce(0) { total, index in
            total + (readerSlotRows.contains(index) ? ReaderImageSlot.reservedRows : 1)
        }
        return top > 0 && lines < readerViewportHeight ? top - 1 : top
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
        unfold(showing: isTarget)
        let rows = readerRows(width: readerViewportWidth)
        guard let index = rows.firstIndex(where: isTarget) else { return }
        guard index >= readerScrollTop else {
            scrollReaderTo(index)
            return
        }
        // Lines, not rows: an image slot takes all the lines it reserves.
        let height = max(1, readerViewportHeight)
        let last = min(rows.count - 1, index + below)
        guard rows[readerScrollTop...last].reduce(0, { $0 + $1.height }) > height else { return }
        var top = last
        var lines = rows[last].height
        while top > 0, lines + rows[top - 1].height <= height {
            top -= 1
            lines += rows[top].height
        }
        // When the target and the lines below it do not fit, the target goes to the top.
        scrollReaderTo(min(top, index))
    }
}
