import ABCore
import TerminalUI

/// The page as text to read: headings, paragraphs, lists, tables and form controls, wrapped to a
/// comfortable measure. Every `@eN` on it takes focus and acts as it does in the semantic tree.
struct ReaderPane: View {
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let state = store
        let actions = input
        let document = store.reader
        let focusMode = store.focusMode
        let chromeExpanded = store.chromeExpanded
        let toolsExpanded = store.toolsExpanded
        let imageMode = store.imageMode
        let prompt = store.prompt
        let placeholder = SemanticTreePane.placeholder(for: store.connection)
        return GeometryReader { proxy in
            let rows = document.rows(
                width: proxy.size.width, focusMode: focusMode, chromeExpanded: chromeExpanded,
                toolsExpanded: toolsExpanded, imageMode: imageMode)
            ReaderLines(
                rows: TUIFormWidgets.readerLines(rows, prompt: prompt), viewport: proxy.size,
                placeholder: placeholder, store: state, input: actions)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(.single, title: "Page (reader)")
    }
}

/// The lines of the reader. The pane scrolls on its own by lines and pages from `readerScrollTop`; focus
/// and search move it through the state as well, and another page starts at its first line.
struct ReaderLines: View {
    let rows: [ReaderRow]
    let viewport: TerminalSize
    let placeholder: String
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let state = store
        let lines = rows
        return ScrollViewReader { proxy in
            ReaderList(rows: lines, width: viewport.width, placeholder: placeholder, store: state, input: input)
                // The wheel scrolls the list on its own; its top line goes back to the state, so `j`, `k` and
                // a page key move on from where the wheel left the pane.
                .onScrollOffsetChange { top in state.commit { $0.syncReaderScrollTop(top) } }
                .onChange(of: state.readerScrollRevision, initial: true) {
                    let top = min(state.state.readerScrollTop, lines.count - 1)
                    if top >= 0 { proxy.scrollTo(lines[top].id, anchor: .top) }
                }
                .onChange(of: state.navigationEpoch) {
                    if let first = lines.first { proxy.scrollTo(first.id, anchor: .top) }
                }
        }
        .onChange(of: viewport, initial: true) { _, size in
            state.commit { $0.setReaderViewport(width: size.width, height: size.height) }
        }
    }

    /// The element number of a focus id such as `@e4`.
    static func number(of rowID: String?) -> Int? {
        guard let rowID, case .element(let number)? = try? Ref(parsing: rowID) else { return nil }
        return number
    }
}

/// The list of reader lines, or one line that says why there are none. An image line is drawn as its
/// slot, eight lines high.
struct ReaderList: View {
    let rows: [ReaderRow]
    let width: Int
    let placeholder: String
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let state = store
        let actions = input
        let paneWidth = width
        if rows.isEmpty {
            Text(placeholder).dim().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            List(rows) { row in
                if let slot = row.imageSlot {
                    ReaderImageSlotRow(slot: slot, refs: row.refs, width: paneWidth, store: state, input: actions)
                } else {
                    ReaderRowLine(row: row, store: state, input: actions)
                }
            }
        }
    }
}

/// One line of the reader. A line with an element takes focus on a click and acts on a second one.
struct ReaderRowLine: View {
    let row: ReaderRow
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let actions = input
        let refs = row.refs
        let focused = ReaderLines.number(of: store.focusedRowID)
        let isFocused = focused.map { refs.contains($0) } ?? false
        // A line with several elements highlights only the focused one; a line with one stays whole.
        let isWholeLineFocused = isFocused && refs.count < 2
        let isMatch = !row.blockID.isEmpty && store.searchMatches.contains(row.blockID)
        let isFold = row.style == .fold
        let gutter = isFold
            ? Text(TUITheme.gutter).foregroundStyle(TUITheme.accent)
            : Text(TUIBadges.gutter(isFocused: isFocused, isMatch: isMatch))
                .foregroundStyle(isFocused ? TUITheme.accent : Self.color(row.style, isFocused: false))
        let content = ReaderLineRenderer.text(row.text, refs: refs, focused: focused, hints: store.hints)
        return (gutter + content)
            .bold(isWholeLineFocused || row.style == .heading || row.style == .activeOption)
            .dim(row.style == .muted)
            .underline(isMatch)
            .foregroundStyle(Self.color(row.style, isFocused: isWholeLineFocused))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .onMouseEvent { event, _ in
                guard event.kind == .down, event.button == .left else { return false }
                if isFold {
                    if row.blockID == ReaderDocument.toolsFoldID {
                        actions.toggleTools()
                    } else {
                        actions.toggleChrome()
                    }
                    return true
                }
                guard let first = refs.first else { return false }
                actions.point(atRow: "@e\(first)")
                return true
            }
    }

    static func color(_ style: ReaderRowStyle, isFocused: Bool) -> Color {
        if isFocused { return TUITheme.accent }
        switch style {
        case .alert: return TUITheme.warning
        case .activeOption: return TUITheme.accent
        case .fold: return TUITheme.textSecondary
        case .heading, .prose, .control, .muted, .option: return .default
        }
    }
}
