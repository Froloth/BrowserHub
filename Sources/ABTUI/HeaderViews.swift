import ABCore
import TerminalUI

/// The first line: the session, its tabs, the browser mode and who has control.
struct HeaderBar: View {
    static let titleLimit = 18

    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let actions = input
        let tabs = store.tabs
        let lease = store.lease
        return HStack(alignment: .top, spacing: 1) {
            Text("●").foregroundStyle(Self.color(of: store.connection))
            Text(store.session.rawValue).bold()
            ForEach(tabs, id: \.id) { tab in
                ClickLabel(text: Self.chip(tab)) { actions.request(.switchTab(tab.id)) }
            }
            Spacer(minLength: 1)
            Text(Self.browserMode(store.headless)).dim()
            Text("·").dim()
            Text(Self.leaseLabel(lease)).bold().foregroundStyle(Self.leaseColor(lease))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 1, alignment: .topLeading)
    }

    static func chip(_ tab: TabInfo) -> Text {
        let title = tab.title.isEmpty ? tab.url : tab.title
        let label = Text("[\(tab.id.rawValue) \(TUIText.clipped(title, to: titleLimit))]")
        return tab.active ? label.bold().underline() : label.dim()
    }

    static func color(of connection: TUIConnection) -> Color {
        switch connection {
        case .connecting: TUITheme.warning
        case .connected: TUITheme.success
        case .disconnected: TUITheme.danger
        }
    }

    static func browserMode(_ headless: Bool?) -> String {
        switch headless {
        case true?: "headless"
        case false?: "headed"
        case nil: "browser"
        }
    }

    static func leaseLabel(_ lease: TUILease) -> String {
        switch lease.state {
        case .agentControl: "AGENT"
        case .handoffRequested: "HUMAN REQUIRED"
        case .humanControl: lease.isHeldHere ? "HUMAN (you)" : "HUMAN (other)"
        }
    }

    static func leaseColor(_ lease: TUILease) -> Color {
        switch lease.state {
        case .agentControl: TUITheme.success
        case .handoffRequested: TUITheme.warning
        case .humanControl: TUITheme.accent
        }
    }
}

/// The second line: back, forward and reload, the address, and the switch between tree and pixels.
struct URLBar: View {
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let actions = input
        let mode = store.mode
        let address = store.url
        return HStack(alignment: .top, spacing: 1) {
            ClickLabel(text: Text("←")) { actions.request(.back) }
            ClickLabel(text: Text("→")) { actions.request(.forward) }
            ClickLabel(text: Text("⟳")) { actions.request(.reload) }
            BusyMark(store: store)
            Text(address.isEmpty ? "about:blank" : address)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            ClickLabel(text: Self.modeLabel("Semantic", isActive: mode == .semantic)) {
                actions.request(.setMode(.semantic))
            }
            ClickLabel(text: Self.modeLabel("Reader", isActive: mode == .reader)) {
                actions.request(.setMode(.reader))
            }
            ClickLabel(text: Self.modeLabel("Pixel", isActive: mode == .pixel)) {
                actions.request(.setMode(.pixel))
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 1, alignment: .topLeading)
    }

    static func modeLabel(_ name: String, isActive: Bool) -> Text {
        isActive ? Text("[\(name)]").bold() : Text(" \(name) ").dim()
    }
}

/// One cell that says a read or an action is under way. Its own view, so the flag repaints one cell
/// and not the whole address line.
struct BusyMark: View {
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        Text(store.isBusy ? "…" : " ")
    }
}

/// One line that says what needs a person: a gate, a held lease, or a lost connection. It takes no
/// row when there is nothing to say.
struct BannerBar: View {
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        if let banner = BrowserTUIState.banner(connection: store.connection, lease: store.lease) {
            Text("▌ " + banner.text)
                .bold()
                .foregroundStyle(banner.tone.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: 1, alignment: .topLeading)
        }
    }
}

/// The last line: key hints and status, the `:` command line, the input of one element, find in page,
/// link hints, or the pixel insert banner.
struct PromptBar: View {
    /// From this width on the prompt line has room for the long hints.
    static let wideHintsWidth = 100
    static let compactHints = "⏎ act · t take · v/p view · l logs · / find · f hint · : cmd · ? help · q quit"
    static let wideHints =
        "⏎ act · t take · h back · v reader · p pixel · l logs · / find · f hint · : cmd · ? help · q quit"
    /// The reader adds focus mode and the section keys to the wide hints.
    static let wideReaderHints =
        "⏎ act · t take · h back · m focus · { } section · l logs · / find · f hint · : cmd · ? help · q quit"
    /// `l` does nothing in the pixel view, which has no logs, so its hints leave it out.
    static let compactPixelHints =
        "i insert · click/drag/wheel → page · p text · t take · : cmd · ? help · q quit"
    static let widePixelHints =
        "i insert · click/drag/wheel → page · p text · t take · h back · : cmd · ? help · q quit"

    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput
    let focus: FocusState<TUIFocusField?>.Binding

    var body: some View {
        let actions = input
        let prompt = store.prompt
        let keyboard = focus
        // The bar reads the focus itself, so it is drawn again when a field that goes away gives the
        // keyboard up. A write that only views on their way out read wakes no one, and the scene then
        // stays as it is until the next key.
        _ = keyboard.wrappedValue
        return content(prompt)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: Self.height(of: prompt), alignment: .topLeading)
            .onSubmit { actions.submit() }
            .onChange(of: Self.field(of: prompt), initial: true) { _, next in keyboard.wrappedValue = next }
    }

    /// What Return does in the input of `editor`: a search box submits, another field is filled and
    /// Control-Return submits its form, and a protected field is only sent.
    static func editorHint(_ editor: TUIEditor) -> String {
        if editor.isSecure { return "⏎ send · esc cancel" }
        return editor.submitsOnReturn ? "⏎ submit · esc cancel" : "⏎ fill · ^⏎ submit · esc"
    }

    /// The key hints of the prompt line at rest, as many as fit in `width` columns.
    static func hints(for mode: BrowserTUIMode, width: Int) -> String {
        let isWide = width >= wideHintsWidth
        if mode == .pixel { return isWide ? widePixelHints : compactPixelHints }
        if mode == .reader, isWide { return wideReaderHints }
        return isWide ? wideHints : compactHints
    }

    /// Lines the bar takes: four for the textarea drawer, one otherwise.
    static func height(of prompt: TUIPrompt) -> Int {
        if case .editor(let editor) = prompt, editor.isMultiline { return 1 + BrowserTUIState.drawerTextLines }
        return 1
    }

    /// The field that has the keyboard while a prompt is open.
    static func field(of prompt: TUIPrompt) -> TUIFocusField? {
        switch prompt {
        case .idle, .hint, .pixelInsert, .select: nil
        case .command: .command
        // The textarea drawer has no field: its keys reach the scene, where Return adds a line.
        case .editor(let editor): editor.isMultiline ? nil : .editor
        case .search: .search
        }
    }

    @ViewBuilder
    private func content(_ prompt: TUIPrompt) -> some View {
        let text = store.binding(\.promptText)
        // A field made anew starts with its cursor at the end of the text it is given.
        let edits = store.promptEdits
        switch prompt {
        case .idle:
            IdlePrompt(store: store)
        case .command:
            HStack(alignment: .top, spacing: 0) {
                Text(":").bold()
                TextField("command", text: text).id(edits).focused(focus, equals: .command)
            }
        case .editor(let editor) where editor.isMultiline:
            TextareaDrawer(editor: editor, store: store)
        case .editor(let editor):
            HStack(alignment: .top, spacing: 1) {
                Text("\(editor.kind.rawValue) @e\(editor.ref) \(TUIText.clipped(editor.label, to: 28)) ▸").bold()
                if editor.isSecure {
                    SecureField("masked input", text: text).id(edits).focused(focus, equals: .editor)
                } else {
                    TextField("text", text: text).id(edits).focused(focus, equals: .editor)
                }
                Text(Self.editorHint(editor)).dim()
            }
        case .search:
            HStack(alignment: .top, spacing: 0) {
                Text("/ ").bold()
                TextField("find in page", text: text).id(edits).focused(focus, equals: .search)
            }
        case .hint:
            HintPrompt(store: store)
        case .pixelInsert:
            Text(BrowserTUIState.pixelInsertBanner).bold().foregroundStyle(TUITone.human.color)
        case .select(let select):
            Text(TUIFormWidgets.selectHint(select)).bold()
        }
    }
}

/// The prompt line while link hints are shown: what was typed and how many hints still match.
struct HintPrompt: View {
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        Text("follow hint ▸ \(store.promptText) (\(store.hints.count) matching · esc cancel)").bold()
    }
}

/// The prompt line at rest: the status of the last action, or the key hints.
struct IdlePrompt: View {
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        let status = store.status
        let mode = store.mode
        if status.isEmpty {
            GeometryReader { proxy in
                Text(PromptBar.hints(for: mode, width: proxy.size.width)).dim()
            }
        } else {
            Text(status)
        }
    }
}
