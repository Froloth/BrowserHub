/// Focus mode: the navigation, banner and sidebars before the main content fold into one line, and so do
/// the page tools and appearance settings between the title and the first paragraph of an article.
extension ReaderDocument {
    /// Less chrome than this many lines stays in view: folding it would save almost nothing.
    public static let minimumFoldedLines = 6
    /// A site search of at most this many lines stays in view above the fold line.
    public static let maximumKeptSearchLines = 3
    /// A paragraph with at least this many characters besides its refs is article text.
    public static let minimumProseCharacters = 40
    /// The block and row id of the fold line.
    public static let foldID = "fold-chrome"
    /// The block and row id of the fold line of the page tools inside the main content.
    public static let toolsFoldID = "fold-tools"

    /// The blocks with the chrome before the first main block replaced by one fold line, followed by that
    /// chrome when `chromeExpanded`. Only chrome is hidden: a block outside every landmark stays, and so
    /// does a site search of at most `maximumKeptSearchLines` lines. Without a main block, or with fewer
    /// than `minimumFoldedLines` lines of chrome, nothing folds, so a page without landmarks never loses
    /// content. The page tools inside the main content fold as `foldedTools` says.
    func foldedBlocks(measure: Int, chromeExpanded: Bool, toolsExpanded: Bool) -> [ReaderBlock] {
        Self.foldedTools(
            foldedChrome(measure: measure, chromeExpanded: chromeExpanded), measure: measure, expanded: toolsExpanded)
    }

    private func foldedChrome(measure: Int, chromeExpanded: Bool) -> [ReaderBlock] {
        guard let mainIndex = blocks.firstIndex(where: { $0.landmark == .main }),
              let firstChrome = blocks[..<mainIndex].firstIndex(where: { $0.landmark == .chrome })
        else { return blocks }
        let leading = blocks[firstChrome..<mainIndex]
        let search = leading.filter { $0.landmark == .chrome && $0.traits.contains(.search) }
        let keepsSearch = Self.lineCount(search, measure: measure) <= Self.maximumKeptSearchLines
        let folds = { (block: ReaderBlock) in
            block.landmark == .chrome && !(keepsSearch && block.traits.contains(.search))
        }
        let lines = Self.lineCount(leading.filter(folds), measure: measure)
        guard lines >= Self.minimumFoldedLines else { return blocks }
        let fold = ReaderBlock(
            id: Self.foldID, kind: .fold(collapsedLines: lines, expanded: chromeExpanded),
            text: Self.foldText(lines: lines, expanded: chromeExpanded))
        let kept = chromeExpanded ? Array(leading) : leading.filter { !folds($0) }
        return Array(blocks[..<firstChrome]) + [fold] + kept + Array(blocks[mainIndex...])
    }

    /// `blocks` with the page tools of an article folded into one line: the controls, short links and
    /// labels between the title heading and the first paragraph, such as language, edit and appearance
    /// settings. They fold only when article text follows them, they take at least `minimumFoldedLines`
    /// lines, and none of them takes text, so a form page never loses a control.
    static func foldedTools(_ blocks: [ReaderBlock], measure: Int, expanded: Bool) -> [ReaderBlock] {
        guard let mainStart = blocks.firstIndex(where: { $0.landmark == .main }) else { return blocks }
        let start = isHeading(blocks[mainStart]) ? mainStart + 1 : mainStart
        guard let prose = blocks[start...].firstIndex(where: isArticleText) else { return blocks }
        var end = start
        while end < prose, isTool(blocks[end]) { end += 1 }
        // A heading right above the text belongs to it.
        while end > start, isHeading(blocks[end - 1]) { end -= 1 }
        let run = blocks[start..<end]
        // Tools have elements to act on; a run of short lines of text alone, such as verse, stays.
        guard run.contains(where: { !$0.refs.isEmpty }), !run.contains(where: { $0.traits.contains(.textInput) })
        else { return blocks }
        let lines = lineCount(run, measure: measure)
        guard lines >= minimumFoldedLines else { return blocks }
        let fold = ReaderBlock(
            id: toolsFoldID, kind: .fold(collapsedLines: lines, expanded: expanded),
            text: toolsFoldText(lines: lines, expanded: expanded), landmark: .main)
        return Array(blocks[..<start]) + [fold] + (expanded ? Array(run) : []) + Array(blocks[end...])
    }

    /// `▸ navigation & toc (27 lines folded) · m toggle`, or the line above the unfolded chrome.
    public static func foldText(lines: Int, expanded: Bool) -> String {
        expanded
            ? "▾ navigation & toc (\(lines) lines shown) · m fold"
            : "▸ navigation & toc (\(lines) lines folded) · m toggle"
    }

    /// `▸ tools & appearance (12 lines folded) · m toggle`, or the line above the unfolded tools.
    public static func toolsFoldText(lines: Int, expanded: Bool) -> String {
        expanded
            ? "▾ tools & appearance (\(lines) lines shown) · m fold"
            : "▸ tools & appearance (\(lines) lines folded) · m toggle"
    }

    private static func lineCount(_ blocks: some Sequence<ReaderBlock>, measure: Int) -> Int {
        blocks.reduce(0) { $0 + ReaderLayout.lines(of: $1, measure: measure).count }
    }

    private static func isHeading(_ block: ReaderBlock) -> Bool {
        if case .heading = block.kind { return true }
        return false
    }

    /// A paragraph of the main content with at least `minimumProseCharacters` characters besides its refs.
    static func isArticleText(_ block: ReaderBlock) -> Bool {
        guard block.landmark == .main, block.kind == .prose else { return false }
        let words = block.text.split(separator: " ").filter { !isRefMark($0) }
        return words.joined(separator: " ").count >= minimumProseCharacters
    }

    /// A block of the page tools: a control, a list item, a heading or a short label of the main content.
    private static func isTool(_ block: ReaderBlock) -> Bool {
        guard block.landmark == .main else { return false }
        switch block.kind {
        case .control, .listItem, .heading: return true
        case .prose: return !isArticleText(block)
        case .tableRow, .alert, .image, .fold: return false
        }
    }

    /// `[e12]`.
    private static func isRefMark(_ word: Substring) -> Bool {
        word.hasPrefix("[e") && word.hasSuffix("]") && word.dropFirst(2).dropLast().allSatisfy(\.isNumber)
            && word.count > 3
    }
}

/// `m`, `:focus`, the fold line, and `{` / `}` between sections, as pure state changes.
extension BrowserTUIState {
    /// The reader lines as the pane draws them, folded when focus mode is on.
    public func readerRows(width: Int) -> [ReaderRow] {
        reader.rows(
            width: width, focusMode: focusMode, chromeExpanded: chromeExpanded, toolsExpanded: toolsExpanded,
            imageMode: imageMode)
    }

    /// `m`: folds the navigation and the page tools back when either was shown, or turns focus mode on
    /// or off.
    public mutating func toggleFocusMode() {
        guard !(focusMode && (chromeExpanded || toolsExpanded)) else {
            chromeExpanded = false
            toolsExpanded = false
            relayoutReader()
            status = "navigation folded · m turns focus mode off"
            return
        }
        setFocusMode(!focusMode)
    }

    /// `:focus on|off`: turns focus mode on or off, with the navigation and the page tools folded.
    public mutating func setFocusMode(_ isOn: Bool) {
        focusMode = isOn
        chromeExpanded = false
        toolsExpanded = false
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

    /// A click on the fold line of the page tools: shows them, or folds them again.
    public mutating func toggleTools() {
        guard focusMode else { return }
        toolsExpanded.toggle()
        relayoutReader()
        status = toolsExpanded ? "page tools shown · m folds them" : "page tools folded"
    }

    /// Unfolds the navigation or the page tools when a line matching `isTarget` is folded inside them.
    mutating func unfold(showing isTarget: (ReaderRow) -> Bool) {
        guard focusMode, !readerRows(width: readerViewportWidth).contains(where: isTarget) else { return }
        let width = readerViewportWidth
        let inChrome = reader.rows(width: width, focusMode: true, chromeExpanded: true, toolsExpanded: toolsExpanded)
        let inTools = reader.rows(width: width, focusMode: true, chromeExpanded: chromeExpanded, toolsExpanded: true)
        if !chromeExpanded, inChrome.contains(where: isTarget) {
            chromeExpanded = true
        } else if !toolsExpanded, inTools.contains(where: isTarget) {
            toolsExpanded = true
        }
        countReaderLines()
    }

    /// `s`: focuses the site search box, unfolding the navigation it is in, and opens its input when this
    /// TUI holds the lease. The first searchbox of the page, else the first field of a `search` landmark.
    mutating func focusSiteSearch() -> [BrowserTUIIntent] {
        let field = reader.blocks.first { $0.traits.isSuperset(of: [.search, .textInput]) }
            ?? reader.blocks.first { $0.kind == .control && $0.traits.contains(.search) }
        guard let number = field?.refs.first else {
            status = "no search box on this page"
            return []
        }
        focusedRowID = "@e\(number)"
        revealReaderLine { $0.refs.contains(number) }
        guard lease.isHeldHere else {
            status = "site search @e\(number) · \(Self.takeoverHint)"
            return []
        }
        return activateFocusedRow()
    }

    /// Counts the reader lines again after the fold or the image mode changed, with the top line kept in
    /// range.
    mutating func relayoutReader() {
        countReaderLines()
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
