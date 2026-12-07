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
        let placeholder = SemanticTreePane.placeholder(for: store.connection)
        return GeometryReader { proxy in
            ReaderLines(
                rows: document.rows(width: proxy.size.width), placeholder: placeholder, store: state, input: actions)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(.single, title: "Page (reader)")
    }
}

/// The lines of the reader, kept scrolled to the focused element and to the current search match.
struct ReaderLines: View {
    let rows: [ReaderRow]
    let placeholder: String
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let state = store
        let actions = input
        let lines = rows
        if lines.isEmpty {
            Text(placeholder).dim().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
                List(lines) { row in
                    ReaderRowLine(row: row, store: state, input: actions)
                }
                .onChange(of: state.focusedRowID) { _, next in
                    let target = Self.number(of: next).flatMap { ReaderDocument.rowID(showing: $0, in: lines) }
                    if let target { proxy.scrollTo(target) }
                }
                .onChange(of: state.searchCursor) { _, next in
                    if let next { proxy.scrollTo(next) }
                }
            }
        }
    }

    /// The element number of a focus id such as `@e4`.
    static func number(of rowID: String?) -> Int? {
        guard let rowID, case .element(let number)? = try? Ref(parsing: rowID) else { return nil }
        return number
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
        let isMatch = !row.blockID.isEmpty && store.searchMatches.contains(row.blockID)
        let badge = TUIBadges.text(for: refs, hints: store.hints)
        return Text(TUIBadges.gutter(isFocused: isFocused, isMatch: isMatch) + badge + row.text)
            .bold(isFocused || !badge.isEmpty || row.style == .heading)
            .dim(row.style == .muted)
            .underline(isMatch)
            .foregroundStyle(Self.color(row.style, isFocused: isFocused))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .onMouseEvent { event, _ in
                guard let first = refs.first, event.kind == .down, event.button == .left else { return false }
                actions.point(atRow: "@e\(first)")
                return true
            }
    }

    static func color(_ style: ReaderRowStyle, isFocused: Bool) -> Color {
        if isFocused { return .cyan }
        switch style {
        case .alert: return .yellow
        case .heading, .prose, .control, .muted: return .default
        }
    }
}
