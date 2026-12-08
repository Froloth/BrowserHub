/// Focus mode: the navigation, banner and sidebars before the main content fold into one line.
extension ReaderDocument {
    /// Less chrome than this many lines stays in view: folding it would save almost nothing.
    public static let minimumFoldedLines = 6
    /// The block and row id of the fold line.
    public static let foldID = "fold-chrome"

    /// The blocks with the chrome before the first main block replaced by one fold line, followed by that
    /// chrome when `chromeExpanded`. Only chrome is hidden: a block outside every landmark stays. Without
    /// a main block, or with fewer than `minimumFoldedLines` lines of chrome, nothing folds, so a page
    /// without landmarks never loses content.
    func foldedBlocks(measure: Int, chromeExpanded: Bool) -> [ReaderBlock] {
        guard let mainIndex = blocks.firstIndex(where: { $0.landmark == .main }),
              let firstChrome = blocks[..<mainIndex].firstIndex(where: { $0.landmark == .chrome })
        else { return blocks }
        let leading = blocks[firstChrome..<mainIndex]
        let lines = leading.reduce(0) { total, block in
            block.landmark == .chrome ? total + ReaderLayout.lines(of: block, measure: measure).count : total
        }
        guard lines >= Self.minimumFoldedLines else { return blocks }
        let fold = ReaderBlock(
            id: Self.foldID, kind: .fold(collapsedLines: lines, expanded: chromeExpanded),
            text: Self.foldText(lines: lines, expanded: chromeExpanded))
        let kept = chromeExpanded ? Array(leading) : leading.filter { $0.landmark != .chrome }
        return Array(blocks[..<firstChrome]) + [fold] + kept + Array(blocks[mainIndex...])
    }

    /// `▸ navigation & toc (27 lines folded) · m toggle`, or the line above the unfolded chrome.
    public static func foldText(lines: Int, expanded: Bool) -> String {
        expanded
            ? "▾ navigation & toc (\(lines) lines shown) · m fold"
            : "▸ navigation & toc (\(lines) lines folded) · m toggle"
    }
}

/// `m`, `:focus`, the fold line, and `{` / `}` between sections, as pure state changes.
extension BrowserTUIState {
    /// The reader lines as the pane draws them, folded when focus mode is on.
    public func readerRows(width: Int) -> [ReaderRow] {
        reader.rows(width: width, focusMode: focusMode, chromeExpanded: chromeExpanded)
    }

    /// `m`: folds the navigation back when it was shown, or turns focus mode on or off.
    public mutating func toggleFocusMode() {
        guard !(focusMode && chromeExpanded) else {
            chromeExpanded = false
            relayoutReader()
            status = "navigation folded · m turns focus mode off"
            return
        }
        setFocusMode(!focusMode)
    }

    /// `:focus on|off`: turns focus mode on or off, with the navigation folded.
    public mutating func setFocusMode(_ isOn: Bool) {
        focusMode = isOn
        chromeExpanded = false
        relayoutReader()
        status = isOn ? "focus mode on" : "focus mode off"
    }

    /// A click on the fold line: shows the folded navigation, or folds it again.
    public mutating func toggleChrome() {
        guard focusMode else { return }
        chromeExpanded.toggle()
        relayoutReader()
        status = chromeExpanded ? "navigation shown · m folds it" : "navigation folded"
    }

    /// Counts the reader lines again after the fold changed, with the top line kept in range.
    private mutating func relayoutReader() {
        readerLineCount = readerRows(width: readerViewportWidth).count
        scrollReaderTo(readerScrollTop)
    }

    /// `{` and `}`: puts the previous or next heading at the top of the pane.
    mutating func jumpSection(_ offset: Int) {
        let rows = readerRows(width: readerViewportWidth)
        let headings = rows.indices.filter { rows[$0].style == .heading && rows[$0].id == rows[$0].blockID }
        guard !headings.isEmpty else {
            status = "no sections"
            return
        }
        let target: Int
        if let cursor = readerSectionCursor {
            target = cursor + offset
        } else if offset > 0 {
            target = headings.firstIndex { $0 > readerScrollTop } ?? headings.count - 1
        } else {
            target = headings.lastIndex { $0 < readerScrollTop } ?? 0
        }
        let index = min(max(0, target), headings.count - 1)
        let row = rows[headings[index]]
        scrollReaderTo(headings[index])
        readerSectionCursor = index
        let title = reader.blocks.first { $0.id == row.blockID }?.text ?? row.text
        status = "section \(index + 1)/\(headings.count) · \(TUIText.clipped(title, to: 40))"
    }
}
