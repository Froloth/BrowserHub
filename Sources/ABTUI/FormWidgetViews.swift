import TerminalUI

/// A line of the semantic tree pane: a row of the tree, or an option of the select popover open below one.
enum TreePaneLine: Sendable, Equatable, Identifiable {
    case row(TreeRow)
    case option(TUISelectPopoverLine)

    var id: String {
        switch self {
        case .row(let row): row.id
        case .option(let option): option.id
        }
    }
}

/// Where the inline form widgets go: the select popover right beneath its element in either pane.
enum TUIFormWidgets {
    /// The reader lines with the options of an open select popover after the last line of its element.
    static func readerLines(_ rows: [ReaderRow], prompt: TUIPrompt) -> [ReaderRow] {
        guard case .select(let select) = prompt,
              let anchor = rows.lastIndex(where: { $0.refs.contains(select.ref) })
        else { return rows }
        let options = BrowserTUIState.popoverLines(for: select).map { line in
            ReaderRow(
                id: line.id, blockID: "", text: line.text, refs: [], style: line.isCursor ? .activeOption : .option)
        }
        return Array(rows[...anchor]) + options + Array(rows[(anchor + 1)...])
    }

    /// The tree rows with the options of an open select popover after the row of its element.
    static func treeLines(_ rows: [TreeRow], prompt: TUIPrompt) -> [TreePaneLine] {
        var lines = rows.map(TreePaneLine.row)
        guard case .select(let select) = prompt,
              let anchor = rows.firstIndex(where: { $0.elementNumber == select.ref })
        else { return lines }
        lines.insert(contentsOf: BrowserTUIState.popoverLines(for: select).map(TreePaneLine.option), at: anchor + 1)
        return lines
    }

    /// The prompt line while a popover is open: which option the cursor is on, and the keys.
    static func selectHint(_ select: TUISelectPrompt) -> String {
        let label = TUIText.clipped(select.label, to: 24)
        return "select @e\(select.ref) \(label) ▸ \(select.cursor + 1)/\(select.options.count)"
            + " · j/k move · ⏎ choose · esc cancel"
    }
}

/// One option of the select popover in the tree pane: indented under its row, the cursor in the accent.
struct PopoverOptionLine: View {
    let line: TUISelectPopoverLine

    var body: some View {
        Text("    " + line.text)
            .bold(line.isCursor)
            .foregroundStyle(line.isCursor ? TUITheme.accent : Color.default)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// The textarea drawer at the bottom of the scene: a header and the last three lines of the text. It
/// takes four lines, so the page pane above stays in view.
struct TextareaDrawer: View {
    let editor: TUIEditor
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        let lines = BrowserTUIState.drawerLines(for: editor, text: store.promptText)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices) { index in
                Text(lines[index])
                    .bold(index == 0)
                    .foregroundStyle(index == 0 ? TUITheme.accent : Color.default)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
