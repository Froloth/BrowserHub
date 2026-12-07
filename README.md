# froloth-browser

A Swift command-line browser for AI agents and people. It drives a real Chrome over the DevTools
protocol, gives agents compact accessibility snapshots with stable `@eN` refs, and hands control to a
person for logins, 2FA, and CAPTCHAs instead of trying to get past them.

## Status

Phases 1–4 are complete, covering headless/headed Chromium driving over CDP, interactive TUI semantic and pixel takeover via standalone `TerminalUI`/`TerminalDriver`, MCP stdio bridge, HAR/trace export, redacted recording/replay, and canonical schema v1 freeze. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the milestone table.

| Area | Commands |
| --- | --- |
| Pages | `open`, `back`, `forward`, `reload`, `snapshot`, `click`, `fill`, `type`, `press`, `wait`, `eval`, `get`, `screenshot`, `pdf`, `upload` |
| Tabs and dialogs | `tab list/new/switch/close`, `dialog status/accept/dismiss` |
| State | `cookie …`, `storage …`, `download list`, `session open/list/close/resume/relaunch`, `connect` |
| Telemetry | `network list/clear/har`, `console list/clear`, `route add/list/remove/clear`, `emulate viewport/ua/reset`, `events`, `trace start/stop` |
| Recording | `record start/stop/status`, `replay` |
| People | `request-human`, `takeover`, `handback`, `wait --for human-done`, `tui` |
| Integration | `mcp`, `schema`, `daemon status/stop`, `install` |

Every command takes `--session <name>` (default `$FROLOTH_BROWSER_SESSION`, then `default`) and `--json`.

## Build and install

Requirements: macOS 15 or later with Xcode (Swift 6.2), and the sibling `TerminalUI` package (see
`Package.swift`). Build outputs go to `/Volumes/eyedisk/build` through `eyebuild`; do not create `.build/`
inside the repository.

```bash
# Xcode (primary): shared scheme "FrolothBrowser" builds froloth-browser, froloth-browserd, and ab-fake-browser
eyebuild xcode-check FrolothBrowser.xcworkspace
xed FrolothBrowser.xcworkspace

# Command line
TMPDIR=/Volumes/eyedisk/tmp eyebuild swift dev -- build
AB="$(TMPDIR=/Volumes/eyedisk/tmp eyebuild swift dev -- build --show-bin-path | tail -1)/froloth-browser"

# Release tarball and SHA-256 manifest (see docs/adr/0008-distribution-and-binary-name.md)
scripts/package-release.sh [--version X.Y.Z] [--output DIR] [--keep-build]
```

Keep `froloth-browser` and `froloth-browserd` in the same directory: the CLI starts the daemon from its own
directory and never searches `PATH`. Another project also ships an `froloth-browser` executable through npm
and Homebrew; [ADR 0008](docs/adr/0008-distribution-and-binary-name.md) explains the collision.

## Browser

The daemon looks for a browser in this order: `FROLOTH_BROWSER_CHROME`, the Chrome for Testing that
`froloth-browser install` manages, then Chrome for Testing, Chrome, Chromium, and Edge in `/Applications`
(on Linux: `google-chrome`, `chromium`, and similar names on `PATH`). Each session gets its own profile
directory; your everyday profile is never used.

```bash
"$AB" install                      # download a pinned Chrome for Testing (--channel, --version, --sha256)
"$AB" install --status
"$AB" connect 127.0.0.1:9222       # attach to a browser you started with --remote-debugging-port=9222
```

`connect` accepts loopback endpoints only. Closing that session disconnects and leaves the browser running.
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
"$AB" tab new https://example.test/docs && "$AB" tab list
"$AB" session close
```

Targets are `@eN` refs, `css=<selector>`, `text=<text>` (case-insensitive substring), or
`role=<role>[name="…"]`. Text and role targets reach into shadow roots and cross-site frames.

With `--json`, stdout carries exactly one envelope:
`{"v":1,"ok":true,"command":"…","data":{…}}` or `{"v":1,"ok":false,"command":"…","error":{"code":…}}`.
Exit codes: 0 success, 1 action failed, 2 usage, 3 timeout, 4 target not found, 5 navigation,
6 policy blocked, 7 human required, 8 session, 9 browser, 10 daemon, 130 interrupted.

## Security and human takeover

- Password values never appear in snapshots or `get`. `fill --secret-env` and `--secret-stdin` keep
  secrets off the command line, out of logs, and out of recordings.
- Session policy: `session open --allow-domain`, `--deny-domain`, and `--no-eval` (also from
  `FROLOTH_BROWSER_*` environment variables) block navigation and page scripts before they run.
- Credential headers (`Authorization`, `Cookie`, `Set-Cookie`, `X-API-Key`, and others) show as
  `[REDACTED]` in `network list` and `network har` unless you pass `--show-sensitive`.
- Logins, 2FA, and CAPTCHAs are never bypassed. When a page shows an auth or CAPTCHA gate, the agent's
  command fails with `human_required` (exit code 7) and the session waits for a person.

Takeover levels (see [ADR 0004](docs/adr/0004-terminal-first-human-takeover.md)):

| Level | How | State kept | State in this repository |
| --- | --- | --- | --- |
| 1 | Semantic control in the terminal (`tui`) | Everything | Available (`TerminalUI` semantic `@eN` tree, `SecureField` masked input, `PtyPair` Chrome E2E) |
| 2 | Pixel view in the terminal with mouse forwarding | Everything | Available (`Page.startScreencast` -> `KittyImage` + `.onMouseEvent` click/scroll) |
| 3 | `takeover --headed`: relaunch with a window | Cookies and tabs | Available |

```bash
"$AB" request-human --reason "2FA code needed"   # agent asks for a person
"$AB" takeover --headed                          # person takes the lease; mutating agent commands wait, then exit 7
"$AB" handback                                   # person returns control
"$AB" wait --for human-done                      # agent waits for that
```

## MCP

`froloth-browser mcp` serves every catalog command as a Model Context Protocol tool over stdio
(`page.open` becomes `page_open`; `hello` and `events.subscribe` are not tools). Example client entry:

```json
{ "mcpServers": { "froloth-browser": { "command": "/absolute/path/to/froloth-browser", "args": ["mcp"] } } }
```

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

`@eN` targets are replayed after a fresh snapshot; `css=`, `text=`, and `role=` targets replay more
reliably.

## HAR and trace

```bash
"$AB" network har --path page.har               # HAR 1.2 of the active tab, credentials redacted
"$AB" network har --show-sensitive              # keeps credentials; default path in the artifacts directory
"$AB" trace start [--categories toplevel …]     # browser-wide Chromium trace
"$AB" trace stop --path trace.json              # {"traceEvents":[…]}; open in Perfetto or chrome://tracing
```

Output files are written atomically with mode 0600. An explicit path must be absolute after resolving it
against the current directory and must not contain `..`. Default paths are under
`$FROLOTH_BROWSER_HOME/artifacts/<session>/`.

## Schema

`froloth-browser schema` prints the frozen v1 contract: `schemaVersion`, `protocolVersion`, exit codes,
error codes, the JSON envelope, every daemon method with its parameters, and every MCP tool. The output
is canonical JSON (sorted keys, two-space indent) and must match
[`Tests/Fixtures/schema-v1.json`](Tests/Fixtures/schema-v1.json) byte for byte. Within schema v1, fields
and commands are only added.

## Testing

```bash
TMPDIR=/Volumes/eyedisk/tmp eyebuild swift dev -- test
swiftlint lint --strict --config .swiftlint.yml
```

| Layer | What | How |
| --- | --- | --- |
| Pure units | Codecs, framer, snapshots, selectors, policy, control lease, HAR builder, recordings, schema freeze | `swift-testing`, no I/O |
| Scripted CDP | `CDPConnection`, router | In-memory transport, no browser |
| Real Chrome | Launch, snapshots, actions, frames, tabs, telemetry, gates | `ABFixtureServer` and headless Chrome |
| CLI black box | Built binaries, daemon lifecycle, JSON envelope, exit codes, login, recording and replay, HAR, trace, schema | Private `FROLOTH_BROWSER_HOME`; `ab-fake-browser` and real Chrome |
| TUI | Declarative views, frame budgets, pixel takeover, and PTY I/O | Headless `TestRenderer`, frame budget profiler, `PtyPair` + real Chrome takeover E2E |

Tests that need Chrome are skipped when no Chromium-family browser is installed.

## Documents

- [docs/VISION.md](docs/VISION.md): goals and requirements
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): architecture, milestones, and measurements
- [docs/adr/](docs/adr/): decision records, including [0007](docs/adr/0007-second-engine-evaluation.md)
  (second engine) and [0008](docs/adr/0008-distribution-and-binary-name.md) (distribution and binary name)
- [AGENTS.md](AGENTS.md): engineering and build/test rules
