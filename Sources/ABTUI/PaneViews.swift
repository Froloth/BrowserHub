import ABCore
import TerminalUI

/// The page as its semantic tree: one line per node, `@eN` refs first, focus on one element.
struct SemanticTreePane: View {
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let state = store
        let actions = input
        let rows = store.rows
        let lines = TUIFormWidgets.treeLines(rows, prompt: store.prompt)
        let placeholder = Self.placeholder(for: store.connection)
        return ScrollViewReader { proxy in
            TreeRows(lines: lines, placeholder: placeholder, store: state, input: actions)
                .onChange(of: state.focusedRowID) { _, next in
                    if let next { proxy.scrollTo(next) }
                }
                .onChange(of: state.searchCursor) { _, next in
                    if let next { proxy.scrollTo(next) }
                }
                // Another page starts at its top, also when it shares refs with the page before.
                .onChange(of: state.navigationEpoch) {
                    if let first = rows.first { proxy.scrollTo(first.id, anchor: .top) }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(.single, title: "Page (semantic)")
    }

    static func placeholder(for connection: TUIConnection) -> String {
        switch connection {
        case .connecting: "loading the page…"
        case .connected: "the page has no content yet · r reads it again"
        case .disconnected: "no page: the session is not reachable"
        }
    }
}

/// The rows of the tree with an open select popover beneath its row, or one line that says why there
/// are none.
struct TreeRows: View {
    let lines: [TreePaneLine]
    let placeholder: String
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let state = store
        let actions = input
        if lines.isEmpty {
            Text(placeholder).dim().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            List(lines) { line in
                switch line {
                case .row(let row):
                    TreeRowLine(row: row, store: state, input: actions)
                case .option(let option):
                    PopoverOptionLine(line: option)
                }
            }
        }
    }
}

/// One line of the tree. A click moves focus to it; a click on the focused line activates it. A search
/// match is marked `•` and underlined; a link hint shows its letters in brackets.
struct TreeRowLine: View {
    static let indentLimit = 12

    let row: TreeRow
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let actions = input
        let rowID = row.id
        let takesFocus = row.elementNumber != nil
        let isFocused = store.focusedRowID == row.id
        let isMatch = store.searchMatches.contains(row.id)
        let badge = TUIBadges.text(for: row.elementNumber.map { [$0] } ?? [], hints: store.hints)
        let indent = String(repeating: "  ", count: min(row.depth, Self.indentLimit))
        return Text(TUIBadges.gutter(isFocused: isFocused, isMatch: isMatch) + badge + indent + row.label)
            .bold(isFocused || !badge.isEmpty)
            .dim(!takesFocus && !isMatch)
            .underline(isMatch)
            .foregroundStyle(isFocused ? TUITheme.accent : Color.default)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .onMouseEvent { event, _ in
                guard takesFocus, event.kind == .down, event.button == .left else { return false }
                actions.point(atRow: rowID)
                return true
            }
    }
}

/// The logs beside the tree: what the agent and the person did, the console, and the network.
struct LogColumn: View {
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LogPane(title: "Action log", log: \.actionLog, store: store)
            LogPane(title: "Console", log: \.consoleLog, store: store)
            LogPane(title: "Network", log: \.networkLog, store: store)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One log, pinned to its newest line until it is scrolled up.
struct LogPane: View {
    let title: String
    let log: any WritableKeyPath<BrowserTUIState, [TUILogLine]> & Sendable
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        let lines = store[log]
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    Text(line.text)
                        .foregroundStyle(line.tone.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(.single, title: title)
    }
}

/// The page as pixels: the newest screencast frame, drawn with the Kitty graphics protocol. A click or
/// a wheel turn on the picture goes to the page at the point it shows.
struct PixelPane: View {
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let actions = input
        let frame = store.pixel
        let graphics = store.graphics
        return GeometryReader { proxy in
            PixelCanvas(frame: frame, graphics: graphics, input: actions, available: proxy.size)
                .onChange(of: proxy.size, initial: true) { _, size in
                    actions.request(.pixelViewport(cols: size.width, rows: size.height))
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(.single, title: "Page (pixel)")
    }
}

/// The picture, sized to the pane: drawn with the Kitty graphics protocol, or with truecolor half blocks
/// in any other terminal. One line while there is no frame.
struct PixelCanvas: View {
    let frame: PixelFrame?
    let graphics: TerminalGraphicsProtocol
    let input: TUIInput
    let available: TerminalSize

    var body: some View {
        let actions = input
        if let frame {
            let fitted = PixelGeometry.fit(pixelSize: frame.image.pixelSize, in: available)
            if graphics == .kitty {
                KittyImage(frame.image, cellSize: fitted)
                    .onMouseEvent { event, rect in actions.pixelMouse(event, imageRect: rect) }
            } else if let rgba = frame.rgba {
                HalfBlockImage(rgba, cellSize: fitted)
                    .onMouseEvent { event, rect in actions.pixelMouse(event, imageRect: rect) }
            } else {
                Text("waiting for a valid PNG frame…").dim()
            }
        } else {
            Text("waiting for the first frame of the page…").dim()
        }
    }
}

/// The marks in front of a line of the page: focus, a search match, and link hints.
enum TUIBadges {
    static func gutter(isFocused: Bool, isMatch: Bool) -> String {
        isFocused ? "▸ " : isMatch ? "• " : "  "
    }

    /// `[a] ` for each hint that names one of `refs`, or nothing.
    static func text(for refs: [Int], hints: [TUIHint]) -> String {
        guard !hints.isEmpty, !refs.isEmpty else { return "" }
        let codes = hints.filter { refs.contains($0.ref) }.map { "[\($0.code)]" }
        return codes.isEmpty ? "" : codes.joined() + " "
    }
}
