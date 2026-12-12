# Automated Chrome commands

The top-level commands of `browserctl`, imported from FrolothBrowser: a Swift command-line browser for AI
agents and people. It drives a real Chrome over the DevTools
protocol, gives agents compact accessibility snapshots with stable `@eN` refs, and hands control to a
person for logins, 2FA, and CAPTCHAs instead of trying to get past them.

## Status

Phases 1–4 are complete, covering headless/headed Chromium driving over CDP, a standalone terminal browser and takeover console (`tui [url]`: reader, semantic and pixel views, Kitty or half-block graphics) on `TerminalUI`/`TerminalDriver`, an MCP stdio bridge (removed in BH-7.4b), HAR/trace export, redacted recording/replay, and a canonical schema freeze (v1, now v2). See [ARCHITECTURE.md](ARCHITECTURE.md) for the milestone table.

| Area | Commands |
| --- | --- |
| Pages | `open`, `back`, `forward`, `reload`, `snapshot`, `click`, `fill`, `type`, `press`, `hover`, `select`, `drag`, `scroll`, `wait`, `eval`, `get`, `screenshot`, `pdf`, `upload` |
| Tabs and dialogs | `tab list/new/switch/close`, `dialog status/accept/dismiss` |
| State | `cookie …`, `storage …`, `download list`, `session open/list/close/resume/relaunch`, `connect` |
| Telemetry | `network list/clear/har`, `console list/clear/capture`, `route add/list/remove/clear`, `emulate viewport/ua/reset`, `events`, `trace start/stop` |
| Recording | `record start/stop/status`, `replay` |
| People | `request-human`, `takeover`, `handback`, `wait --for human-done`, `tui [url]` |
| Integration | `schema`, `daemon status/stop`, `install` |

Every command takes `--session <name>` (default `$BROWSERHUB_SESSION`, then `default`) and `--json`.
Since BH-7.4b they are `browserctl <command>`; the `froloth-browser` executable and its `mcp` command are gone.
The `browser` tool's actions are `browserctl browser <action>`; see the [BrowserHub README](../../README.md) for
the two exit-code tables and the refusal of calls that mix `@eN` refs with element numbers.

## Build and install

Requirements: macOS 26 with Xcode (Swift 6.2). Since BH-7.3 the BrowserHub root `Package.swift` builds
these targets; run the commands below from the repository root. `TerminalUI` resolves from its Git tag, or
from `TERMINAL_UI_PATH` for local development. Build outputs go to `eyebuild`-managed directories; do not
create `.build/` inside the repository.

```bash
# Command line
export TMPDIR="$(eyebuild dir tmp)"
eyebuild swift dev -- build
AB="$(eyebuild swift dev -- build --show-bin-path | tail -1)/browserctl"

# Release tarball and SHA-256 manifest (see docs/automated-chrome/adr/0008-distribution-and-binary-name.md)
scripts/package-release.sh [--version X.Y.Z] [--output DIR] [--keep-build]
```

The commands start the daemon as `browserctl daemon` from the same executable and never search `PATH`. Its
home is `BROWSERHUB_HOME` (default `~/Library/Application Support/BrowserHub`). The `FROLOTH_BROWSER_*`
variables are no longer read: setting one is an error that names its replacement (`BROWSERHUB_SESSION`,
`BROWSERHUB_AUTOMATED_CHROME`, `BROWSERHUB_ALLOW_DOMAINS`, `BROWSERHUB_DENY_DOMAINS`, `BROWSERHUB_NO_EVAL`,
`BROWSERHUB_SEARCH_URL`, `BROWSERHUB_CFT_MANIFEST_URL`, `BROWSERHUB_HOME` and the `BROWSERHUB_*_IDLE_SECONDS`
variables). With the default home, named profiles of the old home are copied on the daemon's first start; the
old folder stays.

## Browser

The daemon looks for a browser in this order: `BROWSERHUB_AUTOMATED_CHROME`, the Chrome for Testing that
`browserctl install` manages, then Chrome for Testing, Chrome, Chromium, and Edge in `/Applications`
(on Linux: `google-chrome`, `chromium`, and similar names on `PATH`). Each session gets its own profile
directory; your everyday profile is never used.

```bash
"$AB" install                      # download a pinned Chrome for Testing (--channel, --version, --sha256)
"$AB" install --status
"$AB" connect 127.0.0.1:9222       # attach to a browser you started with --remote-debugging-port=9222
```

`connect` accepts loopback endpoints only. Closing that session disconnects and leaves the browser running.
browserctl does not change a connected browser's download settings, so `download list` and
`wait --download` work only in sessions it starts.
On macOS, Chrome needs a logged-in desktop session even when headless.

## Quickstart

```bash
"$AB" open https://example.test/login
"$AB" snapshot                                   # interactive elements with @eN refs
"$AB" fill @e1 agent@example.test
"$AB" fill @e2 --secret-env LOGIN_PASSWORD       # or --secret-stdin; never put secrets in argv
"$AB" click 'role=button[name="Continue"]' --snapshot
"$AB" get url
"$AB" snapshot --mode text --max-tokens 400      # Markdown text, cut to a budget
"$AB" hover @e3                                  # move the pointer over an element
"$AB" select 'role=combobox[name="Country"]' us  # options by value or label, chosen with keys or clicks
"$AB" drag @e5 @e6                               # pointer drag; the browser's own drag-and-drop when draggable
"$AB" scroll --dy 600                            # wheel at the viewport middle; or over a target, or --x/--y
"$AB" tab new https://example.test/docs && "$AB" tab list
"$AB" session close
```

Targets are `@eN` refs, `css=<selector>`, `text=<text>` (case-insensitive substring), or
`role=<role>[name="…"]`. Text and role targets reach into shadow roots and cross-site frames.

With `--json`, stdout carries exactly one envelope:
`{"v":1,"ok":true,"command":"…","data":{…}}` or `{"v":1,"ok":false,"command":"…","error":{"code":…}}`.
Exit codes: 0 success, 1 action failed, 2 usage, 3 timeout, 4 target not found, 5 navigation,
6 policy blocked, 7 human required, 8 session, 9 browser, 10 daemon, 130 interrupted.

## What sites can detect

The browser that `session open` starts is a work engine for agent-only tasks and the terminal browser.
Sites can tell it is automated: `navigator.webdriver` is `true`, and headless Chrome reports
`HeadlessChrome` in its user agent. `session open` prints these signals (`browser.detectable` in
`--json`), and nothing tries to hide them. Use your own browser for work that must not look automated.

Within that, these commands add no further traces by default:

- Input is trusted (`Input.*`): clicks, keys, `select` (keyboard type-ahead or list-box clicks), and
  drag-and-drop (the browser's own drag). `fill` refuses date, time, color, and range inputs; enter them
  with `type` and `press`.
- Scripts run in an isolated world that sees the DOM but not page variables. `eval --main-world` and
  `wait --fn … --main-world` run beside the page's scripts, which pages can detect; `eval` reports the
  `world` it used.
- `Runtime.enable` is not sent. `console list` shows page messages only after `console capture on`
  (per tab; pages can detect it; a relaunch turns it off again).

## Security and human takeover

- Password values never appear in snapshots or `get`. `fill --secret-env` and `--secret-stdin` keep
  secrets off the command line, out of logs, and out of recordings.
- Session policy: `session open --allow-domain`, `--deny-domain`, and `--no-eval` (also from
  `FROLOTH_BROWSER_*` environment variables) block navigation and page scripts before they run.
- Credential headers (`Authorization`, `Cookie`, `Set-Cookie`, `X-API-Key`, and others) show as
  `[REDACTED]` in `network list` and `network har` unless you pass `--show-sensitive`.
- Logins, 2FA, and CAPTCHAs are never bypassed. When a page shows an auth or CAPTCHA gate, the agent's
  command fails with `human_required` (exit code 7) and the session waits for a person.

Takeover levels (see [ADR 0004](adr/0004-terminal-first-human-takeover.md)):

| Level | How | State kept | State in this repository |
| --- | --- | --- | --- |
| 1 | Semantic control in the terminal (`tui`) | Everything | Available (`TerminalUI` semantic `@eN` tree, `SecureField` masked input, `PtyPair` Chrome E2E) |
| 2 | Pixel view in the terminal with mouse and keyboard forwarding | Everything | Available (`Page.startScreencast` -> `KittyImage`, or truecolor `HalfBlockImage` elsewhere; click, right/middle click, drag, wheel, `i` insert mode) |
| 3 | `takeover --headed`: relaunch with a window | Cookies and tabs | Available |

```bash
"$AB" request-human --reason "2FA code needed"   # agent asks for a person
"$AB" takeover --headed                          # person takes the lease; mutating agent commands wait, then exit 7
"$AB" handback                                   # person returns control
"$AB" wait --for human-done                      # agent waits for that
```

## Terminal browser (`tui`)

```bash
"$AB" tui example.com                            # start the daemon and session, open the page, take control
"$AB" tui                                        # watch a running session; or start an empty browser
"$AB" tui --takeover --headed                    # take over a running session in a visible window
"$AB" tui example.com --mode pixel --graphics half-block --hide-logs
```

With a URL, or when there is no session yet, `tui` starts the daemon and the session, opens the page in the
reader view, and holds the control lease until you quit (`q` hands it back). Without a URL it attaches to
the running session in the semantic view and only watches until you press `t`. `--mode` picks `semantic`,
`reader`, or `pixel`; `--graphics auto` (the default) uses Kitty graphics in Kitty and Ghostty and
truecolor half blocks (`▀`) everywhere else, including tmux.

| Key | Action |
| --- | --- |
| `v` / `p` | Reader view ⇄ semantic `@eN` tree / pixel view ⇄ the last text view (also the clickable `[Semantic] [Reader] [Pixel]` chips) |
| `↑` `↓` `j` `k`, `⏎` | Move focus between `@eN` elements and act on one: click, or open a masked input for a password field |
| `/`, `n` `N` | Find text in the page (case-insensitive), then step through the matches |
| `f` | Link hints: type the letters shown next to an element to focus and activate it |
| `l` | Show or hide the log column (hidden automatically below 64 columns) |
| `i` | Pixel view: send every key straight to the page until `Esc` or `Ctrl+]`; typed text is never stored or shown |
| `o`, `:` | Open a URL; command line (`reader`, `semantic`, `pixel`, `logs`, `find <text>`, `graphics kitty\|half-block`, …) |
| `t`, `h`, `q` | Take over, hand back, quit |

The reader view wraps headings, paragraphs with inline links (`Reset it [e7]`), lists, tables, callouts,
image alt text and form controls (`[e2] Password: ••••`, `[x] [e3] Remember me`, `[ Sign in · e4 ]`) to a
45–75 column measure. Password values never reach a terminal cell, a log or an event.

## MCP

The MCP server of `froloth-browser` is gone (BH-7.4b). `browserctl mcp` serves one `browser` tool; its
`automated_chrome` engine drives the same sessions (`--session`). HAR, traces, recording, dialogs, downloads,
human handover and profile selection are command-line only.

## Recording and replay

```bash
"$AB" record start
"$AB" open https://example.test/login
"$AB" fill css=input[name=email] agent@example.test
"$AB" fill css=input[name=password] --secret-env LOGIN_PASSWORD
"$AB" press Enter
"$AB" record stop --path login.json             # mode 0600; default: the session artifacts directory

LOGIN_PASSWORD=… "$AB" replay login.json --session other
```

A recording keeps `open`, `click`, `fill`, `type`, `press`, `back`, `forward`, `reload`, and `tab`
commands. It never stores a secret:

- `fill --secret-env NAME` is stored as `{"secretEnv":"NAME","redacted":true}`; `replay` reads `NAME` from
  its own environment and fails with exit code 2 before running anything when it is unset.
- A `fill` or `type` with `--secret-stdin`, or into a password input (checked fail-closed: an element that
  cannot be inspected counts as a password input), is stored as `{"redacted":true}` without the value.
  `replay` refuses such a recording with exit code 2.
- Input a person made during takeover is stored only as a marker; `replay` refuses it too.

`@eN` targets replay on pages that number their elements differently: while recording, the daemon stores
up to three selectors for the ref (from attributes and button or link text, never from a field value), and
`replay` uses the first one that matches before it falls back to the ref after a fresh snapshot.

## HAR and trace

```bash
"$AB" network har --path page.har               # HAR 1.2 of the active tab, credentials redacted
"$AB" network har --show-sensitive              # keeps credentials; default path in the artifacts directory
"$AB" trace start [--categories toplevel …]     # browser-wide Chromium trace
"$AB" trace stop --path trace.json              # {"traceEvents":[…]}; open in Perfetto or chrome://tracing
```

Output files are written atomically with mode 0600. An explicit path must be absolute after resolving it
against the current directory and must not contain `..`. Default paths are under
`$BROWSERHUB_HOME/artifacts/<session>/`.

## Schema

`browserctl schema` prints the frozen v2 contract: `schemaVersion`, `protocolVersion`, exit codes,
error codes, the JSON envelope, and every daemon method with its parameters. The output is canonical JSON
(sorted keys, two-space indent) and must match [`Tests/Fixtures/schema-v2.json`](../../Tests/Fixtures/schema-v2.json)
byte for byte. Within schema v2, fields and commands are only added.

Version 2 (BH-7.5) is version 1 without the MCP tools of the removed `froloth-browser mcp`: the top-level
`mcpTools` list (71 tools) and each command's `mcpTool` name are gone, and `schemaVersion` is 2. Commands,
parameters, exit codes, error codes, the envelope (`"v": 1`) and `protocolVersion` did not change.
`schema-v1.json` was removed with it; there is no compatibility period.

## Testing

```bash
TMPDIR="$(eyebuild dir tmp)" eyebuild swift dev -- test
swiftlint lint --strict --quiet
```

| Layer | What | How |
| --- | --- | --- |
| Pure units | Codecs, framer, snapshots, selectors, policy, control lease, HAR builder, recordings, schema freeze | `swift-testing`, no I/O |
| Scripted CDP | `CDPConnection`, router | In-memory transport, no browser |
| Real Chrome | Launch, snapshots, actions, frames, tabs, telemetry, gates | `ABFixtureServer` and headless Chrome |
| CLI black box | Built binaries, daemon lifecycle, JSON envelope, exit codes, login, recording and replay, HAR, trace, schema | Private `BROWSERHUB_HOME`; `ab-fake-browser` and real Chrome |
| TUI | Declarative views, reader, search, hints, frame budgets, pixel takeover (Kitty and half blocks), and PTY I/O | Headless `TestRenderer`, frame budget profiler, `PtyPair` + real Chrome takeover and standalone-browser E2E |

Tests that need Chrome are skipped when no Chromium-family browser is installed.

## Documents

- [VISION.md](VISION.md): goals and requirements
- [ARCHITECTURE.md](ARCHITECTURE.md): architecture, milestones, and measurements
- [adr/](adr/): decision records, including [0007](adr/0007-second-engine-evaluation.md)
  (second engine) and [0008](adr/0008-distribution-and-binary-name.md) (distribution and binary name)
- [tui-design/](tui-design/): the terminal browser's design tokens (`DESIGN.md`, `PRODUCT.md`, `.design-env/`)
  and drafts
- [AGENTS.md](../../AGENTS.md): engineering and build/test rules

## License

These commands are part of [BrowserHub](../../README.md) and are distributed under the GNU General Public
License v3.0; see [LICENSE](../../LICENSE). Its temporary third-party dependencies (SwiftNIO and Swift Argument
Parser, Apache-2.0) are listed in [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md).
