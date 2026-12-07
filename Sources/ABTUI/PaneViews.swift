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
        let placeholder = Self.placeholder(for: store.connection)
        return ScrollViewReader { proxy in
            TreeRows(rows: rows, placeholder: placeholder, store: state, input: actions)
                .onChange(of: state.focusedRowID) { _, next in
                    if let next { proxy.scrollTo(next) }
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

/// The rows of the tree, or one line that says why there are none.
struct TreeRows: View {
    let rows: [TreeRow]
    let placeholder: String
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let state = store
        let actions = input
        if rows.isEmpty {
            Text(placeholder).dim().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            List(rows) { row in
                TreeRowLine(row: row, store: state, input: actions)
            }
        }
    }
}

/// One line of the tree. A click moves focus to it; a click on the focused line activates it.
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
        let indent = String(repeating: "  ", count: min(row.depth, Self.indentLimit))
        return Text((isFocused ? "▸ " : "  ") + indent + row.label)
            .bold(isFocused)
            .dim(!takesFocus)
            .foregroundStyle(isFocused ? Color.cyan : Color.default)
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
        return GeometryReader { proxy in
            PixelCanvas(frame: frame, input: actions, available: proxy.size)
                .onChange(of: proxy.size, initial: true) { _, size in
                    actions.request(.pixelViewport(cols: size.width, rows: size.height))
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(.single, title: "Page (pixel)")
    }
}

/// The picture, sized to the pane, or one line while there is no frame.
struct PixelCanvas: View {
    let frame: PixelFrame?
    let input: TUIInput
    let available: TerminalSize

    var body: some View {
        let actions = input
        if let frame {
            KittyImage(frame.image, cellSize: PixelGeometry.fit(pixelSize: frame.image.pixelSize, in: available))
                .onMouseEvent { event, rect in
                    guard let intent = PixelGeometry.intent(for: event, imageRect: rect, frame: frame) else {
                        return false
                    }
                    actions.request(intent)
                    return true
                }
        } else {
            Text("waiting for the first frame of the page…").dim()
        }
    }
}
