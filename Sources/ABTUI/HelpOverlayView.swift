import TerminalUI

/// What the help overlay lists: every key of the scene and every verb of the `:` command line.
public enum TUIHelp {
    public static let lines: [String] = keys + semantic + reader + pixel + commands

    private static let keys = [
        "Keys",
        "  ?              show or hide this help (Esc and q close it too)",
        "  :              open the command line",
        "  o              open a URL or search (:open), as a click on the address",
        "  q              quit; control goes back to the agent",
        "  t  h           take control / hand control back",
        "  r  R           read the session again / reload the page",
        "  [  ]           back / forward",
        "  1-9            switch to tab t1 … t9",
        "  v              reader view, or back to the semantic tree",
        "  p              pixel view, or back to the text view",
        "  l              show or hide the logs (text views)",
        "  /  n  N        find in page, next match, previous match",
        "  f              link hints: type the letters to follow one",
        "  Ctrl+L         clear and redraw the terminal",
        "  Esc            clear the status line, or close a prompt",
        ""
    ]

    private static let semantic = [
        "Semantic view",
        "  j  k  ↑  ↓     move focus between elements",
        "  g  G  Home End first / last element",
        "  PgUp  PgDn     move focus ten elements",
        "  Return  Space  act on the focused element",
        "  j  k  Return   in an open select: move, choose (Esc cancels)",
        ""
    ]

    private static let reader = [
        "Reader view",
        "  j  k  ↑  ↓     scroll one line",
        "  Space  PgDn    scroll one page down",
        "  Shift+Space  PgUp   scroll one page up",
        "  Ctrl+D  Ctrl+U scroll half a page down / up",
        "  g  G  Home End top / bottom of the page",
        "  Tab  Shift+Tab focus the next / previous element",
        "  Return         act on the focused element: toggle, open a select or input",
        "  m              focus mode: fold the navigation before the main text",
        "  {  }           previous / next section heading",
        "  s              site search: focus the search box of the page and type",
        "  I              inline images: 8-line slots, or one line each (auto / off)",
        "  Ctrl+Return  Ctrl+D  in a textarea: send the text (Return adds a line)",
        ""
    ]

    private static let pixel = [
        "Pixel view",
        "  click  drag  wheel   act on the page where the pointer is",
        "  j  k  ↑  ↓  PgUp  PgDn   scroll the page",
        "  i              insert: every key goes to the page",
        "  Esc  Ctrl+]    leave insert mode",
        ""
    ]

    private static let commands = [
        "Commands (type after :)",
        "  q  quit  exit             quit",
        "  t  takeover               take control",
        "  h  handback               hand control back to the agent",
        "  open  goto <url|words>    open a page, or search for the words",
        "  back  forward  reload     history and reload",
        "  click @eN                 click an element",
        "  fill @eN [text]           replace the text of an input",
        "  type @eN [text]           type into an input key by key",
        "  press <key> [@eN]         press a key, such as Enter",
        "  tab tN                    switch to a tab",
        "  tab new [url]             open a tab",
        "  tab close [tN]            close a tab (never the last one)",
        "  semantic  reader  pixel   switch the view",
        "  logs                      show or hide the logs",
        "  find <text>               find in page",
        "  focus [on|off|toggle]     reader focus mode (fold the navigation)",
        "  graphics kitty [--force]  draw pixels as Kitty images",
        "  graphics half-block       draw pixels as half blocks",
        "  images [auto|half-block|off]  reader images (no argument toggles)",
        "  r  refresh  snapshot      read the session again",
        "  help                      show this help"
    ]
}

/// The overlay that lists every key and command in place of the panes. It scrolls with `j`, `k`, the
/// arrows and the page keys, and closes with `?`, `q` or Escape.
struct HelpOverlayView: View {
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        let state = store
        let top = store.helpScrollTop
        return GeometryReader { proxy in
            HelpLines(top: top, height: proxy.size.height, store: state)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .border(.single, title: "Help · j/k scroll · ? or Esc closes")
    }
}

/// The help lines that fit from `top`. Section titles are bold.
struct HelpLines: View {
    let top: Int
    let height: Int
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        let state = store
        let lines = TUIHelp.lines
        let start = min(max(0, top), max(0, lines.count - 1))
        let end = min(lines.count, start + max(1, height))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(start..<end) { index in
                Text(lines[index]).bold(!lines[index].hasPrefix(" ")).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: height, initial: true) { _, next in
            state.commit { $0.setHelpViewport(height: next) }
        }
    }
}
