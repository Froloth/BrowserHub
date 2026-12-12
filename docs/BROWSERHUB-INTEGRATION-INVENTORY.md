# BrowserHub Integration Inventory

Status: input for the owner's integration decision, 2026-12-12. Direction set by the owner: BrowserHub is
the main project and FrolothBrowser's capabilities move into it. No Chrome-parity work starts until the
integration approach is chosen.

Baselines: FrolothBrowser `main` at `07c9e24`, BrowserHub `main` at `c68b6de` (after
BH-2). BrowserHub was read, not changed. Paths without a prefix are relative to `Sources/` in this
repository; `BH:` paths are relative to BrowserHub's `Sources/BrowserKit/`.

## 1. BrowserHub rules that decide the integration

From BrowserHub `AGENTS.md` and `docs/MIGRATION_PLAN.md`:

- **Core rule, above feature parity:** websites must not be able to tell that automation operates the
  browser. Trusted input only (CDP `Input.*` or macOS events); nothing in the page's main world (no
  globals, wrappers or DOM attributes); page-reading scripts and `js` only in an isolated world; no
  `navigator.webdriver`, `--enable-automation` or `Runtime.enable` traces; no `userGesture`. Every engine
  PR reports `Tests/Fixtures/signals.html`, and any signal fails it. The one exception is
  `navigator.webdriver = true` in the debugging-only `devtools` engine.
- **Engines that use the user's own browser and logins (`extension`, `apple_events`) are the default.**
  `devtools` (separate profile, owned loopback port) is for debugging.
- **Zero third-party libraries**, including copied ones. Only Swift, the standard library and Apple
  frameworks.
- Keep the mac-cu 2.3.0 `browser` tool contract (one tool, 20 actions) unless the plan records a change.
- Scope is desktop browsers on the Mac (macOS 26). Work follows the BH-n PR order; user-interaction
  changes wait for owner review.
- CAPTCHAs and human checks go to the user; no fingerprint spoofing, mass accounts or rate-limit evasion.

## 2. FrolothBrowser targets

Swift 6 language mode with `treatAllWarnings(as: .error)`, `ExistentialAny`, `InternalImportsByDefault`,
`MemberImportVisibility`; macOS 15 and Linux CI. 32,283 source lines, 19,044 test lines.

| Target | Kind | Files | Lines | Depends on | Role |
| --- | --- | ---: | ---: | --- | --- |
| `ABCore` | pure | 38 | 4,875 | — | Value types: AX tree, ref table, snapshot normalizer, target grammar, control lease, errors, paths |
| `ABProtocol` | pure | 27 | 3,687 | ABCore | JSON-RPC methods, `CommandCatalog`, schema v1, HAR builder |
| `ABTUI` | pure | 32 | 5,177 | ABCore, ABProtocol, TerminalUI | Terminal browser views and state (reader, semantic, pixel) |
| `ABSystem` | boundary | 6 | 650 | — | Process spawning, build identity, platform calls |
| `ABTransport` | boundary | 1 | 104 | ABCore, NIOCore, NIOPosix | NDJSON framing over NIO |
| `ABCDP` | boundary | 9 | 1,235 | ABCore, ABTransport, NIO (Core, Posix, HTTP1) | CDP codec, pipe and WebSocket transports |
| `ABChromium` | boundary | 40 | 7,263 | ABCore, ABCDP, ABSystem, ABTransport, NIOPosix | Chrome launch, tabs, pages, actions, snapshot, telemetry |
| `ABDaemon` | boundary | 29 | 3,676 | ABCore, ABProtocol, ABSystem, ABTransport, ABChromium, NIO | Socket server, router, sessions, janitor, journal |
| `ABClient` | boundary | 2 | 337 | ABCore, ABProtocol, ABSystem, ABTransport, NIO | Daemon client and auto-start |
| `ABMCP` | boundary | 4 | 394 | ABCore, ABProtocol, ABClient, ABSystem | stdio MCP server generated from the catalog |
| `froloth-browser` | executable | 26 | 4,018 | all of the above, TerminalUI/TerminalDriver, ArgumentParser | CLI, `tui`, `mcp` |
| `froloth-browserd` | executable | 1 | 39 | ABCore, ABDaemon, ABSystem | Daemon entry point |
| `ABFixtureServer`, `ab-fake-browser` | test support | 7 | 828 | NIO / ABCore | Local fixture HTTP server, stand-in browser |

External packages (`Package.resolved`): `swift-nio` (with `swift-atomics`, `swift-collections`,
`swift-system`) and `swift-argument-parser`. NIO is imported in 13 files across 7 targets; ArgumentParser
in 23 CLI files. `TerminalUI` is a Froloth repository (sibling path or `Froloth/TerminalUI` 0.2.2).

For comparison, BrowserHub is 1,818 lines in `BrowserKit` and `browserctl` (Swift 5 language mode,
macOS 26, no dependencies) with 30 tests.

## 3. Public surface

- **Schema v1** (`Tests/Fixtures/schema-v1.json`, 136,711 bytes, frozen; only additions allowed): 72
  commands, 70 MCP tools, 17 error codes, 12 exit codes, protocol version 1.
- **RPC methods:** 72 cases in `RPCMethod` (`ABProtocol/Methods.swift:4-76`): `hello`, `daemon.*`,
  `session.open/list/close/resume/relaunch/connect`, 18 `page.*` (open, snapshot, click, fill, type, press,
  wait, eval, screenshot, get, back, forward, reload, upload, pdf, screencast, hover, select, drag,
  scroll), `tab.*`, `dialog.*`, `cookie.*`, `storage.*`, `download.*`, `network.*`, `console.*`,
  `route.*`, `emulate.*`, `events.*`, `control.*` (status, requestHuman, takeover, handback,
  waitHumanDone, humanInput), `trace.*`, `record.*`.
- **MCP tools:** 70, one per method except `hello` and `events.subscribe`, generated from
  `CommandCatalog` (`ABMCP/MCPToolCatalog.swift:9`), named with dots turned into underscores.
- **CLI:** 46 top-level commands (`froloth-browser/Commands.swift:23-65`); CLI-only: `replay`,
  `events --watch`, `tui`, `schema`, `install`, `mcp`.

BrowserHub's surface is one MCP tool `browser` with 20 actions and 3 engines (`BH:MCP.swift:10-33`), the
same actions on `browserctl`, and a hello/status/args daemon protocol.

## 4. Daemon, sessions and profiles

| | FrolothBrowser | BrowserHub |
| --- | --- | --- |
| Daemon | `froloth-browserd`, one per home, `flock` instance lock, auto-started by clients, build-identity handshake, 5 min idle exit | `browserctl daemon`, `flock` singleton, auto-spawned, 60 s after last client |
| IPC | Unix socket, JSON-RPC 2.0 NDJSON, 16 MiB frames | Unix socket, NDJSON `hello`/`status`/`args`, peer uid checked |
| Home | `FROLOTH_BROWSER_HOME` or `~/Library/Application Support/froloth-browser`: `run/`, `logs/`, `artifacts/`, `sessions/<id>/`, `profiles/<name>/` | `BROWSERHUB_HOME` or `~/Library/Application Support/BrowserHub`: `devtools-profile/`, `devtools-chrome.json`, socket, lock |
| Browsers | One Chrome per named session; ephemeral or named profiles; headless by default, headed relaunch carries cookies and tabs; session journal and resume; janitor for leftovers | One owned `devtools` Chrome, adopted again only after pid, start time, executable, port and listener match |
| Transport | `--remote-debugging-pipe` (no port); `session connect` attaches to a loopback debugging port | `--remote-debugging-port=0` on 127.0.0.1, WebSocket |
| Coordination | Per-session control lease between agent and person (`ABCore` state machine); no cross-agent queue | FIFO queue per engine for write actions, `coordination.waiting` / `waited_seconds`, session identity of Claude Code, Codex, Paseo |

## 5. CDP traffic and page detectability

Domains enabled (`ABChromium/`):

| Call | Where | When | Detectable by the page |
| --- | --- | --- | --- |
| `Target.setDiscoverTargets` | `BrowserTabs+Discovery.swift:32` | session start | no (browser level) |
| `Target.attachToTarget` (flatten) | `BrowserPage+Attachment.swift:57` | first command to a tab | low |
| `Page.enable`, `DOM.enable` | `BrowserPage+Attachment.swift:66-67`, OOPIF `:144-147` | every attach | low |
| **`Runtime.enable`** | `BrowserPage+Attachment.swift:68`, OOPIF `:150` | every attach, never disabled | **yes** (console argument serialization probes) |
| `Network.enable`, `Log.enable` | `BrowserPage+Telemetry.swift:47-48` | every attach | low |
| `Target.setAutoAttach` | `BrowserPage+Attachment.swift:71`, `:154` | every attach | low |
| `Fetch.enable` (`*`) | `BrowserPage+InterceptionAndEmulation.swift:57` | only while route rules exist | **yes** (request timing) |
| `Emulation.setDeviceMetricsOverride`, `setUserAgentOverride` | same file `:107`, `:123` | only on `emulate` | **yes** (visible overrides) |
| `Browser.setDownloadBehavior` | `BrowserDownloads.swift:42` | every session start, including `connect` | no, but changes the user's Chrome on `connect` |
| `Page.startScreencast`, `Tracing.start` | `BrowserPage+Screencast.swift:107`, `BrowserTracing.swift:37` | TUI / trace only | low |

Never sent: `Page.addScriptToEvaluateOnNewDocument`, `userGesture`, `Debugger.*`, `Overlay.*`. No
`--enable-automation` or `--disable-blink-features`; a test asserts no `AutomationControlled` argument
(`Tests/ABChromiumTests/BrowserLocatorTests.swift:170`). `navigator.webdriver` under
`--remote-debugging-pipe` and the headless user agent are **not measured** with `signals.html`.

Script execution context:

- Isolated world `froloth-browser` (`BrowserPage+Attachment.swift:291`): `css=` resolution, viewport
  measuring, Web Storage access, `body.innerText` wait, drag handles, scroll-idle wait. It keeps
  `globalThis.__abDomSeq` and a `MutationObserver` (`__abDomObserver`) in that world
  (`PageInspector.swift:24-38`), invisible to the main world.
- **Main world:** every `@eN`, `text=` and `role=` target is resolved with `DOM.resolveNode` without an
  `executionContextId` (`TargetResolver.swift:97`, `SelectorResolver.swift:45-48`), so actionability,
  fill, select, value, html and attribute scripts run in the main world through `Runtime.callFunctionOn`.
  The hit test and the scroll fallback (`PageInspector+HitTest.swift:59-139`), the page summary after each
  action (`BrowserPage+Attachment.swift:230-264`), `readyState` waits, `wait --fn`, image rects and user
  `eval` (`BrowserPage.swift:265`) also use the main world.
- No DOM attributes are written and no elements are injected; `DOM.setFileInputFiles` is the only DOM
  write. Refs live in a Swift `RefTable` keyed by `(frameID, loaderID, backendNodeId)`
  (`ABCore/RefTable.swift:28-38`).

## 6. Input

| Action | Mechanism | Evidence |
| --- | --- | --- |
| click, double click, hover, scroll, press, pixel-view input | `Input.dispatchMouseEvent` / `dispatchKeyEvent` (trusted) | `ActionExecutor.swift:263-293`, `ActionExecutor+Advanced.swift:98-110,191-197`, `ActionExecutor.swift:151-163`, `BrowserPage+Control.swift:151-177` |
| fill (text) | `DOM.focus`, script selection, Backspace key, `Input.insertText` | `ActionExecutor.swift:328-346` |
| type | `dispatchKeyEvent` per ASCII character, `insertText` otherwise | `ActionExecutor+Keyboard.swift:6-58` |
| **fill on `<select>` and date/time/color/range inputs** | value setter plus synthetic `input`/`change` (untrusted) | `ActionExecutor.swift:208-238` |
| **click on `<option>`, `select` command** | `selected = true` plus synthetic events | `ActionExecutor.swift:141,208-217`, `ActionExecutor+Advanced.swift:13-39` |
| **drag on `draggable` sources** | real mouse events plus synthetic `DragEvent`s | `ActionExecutor+Drag.swift:73-106,224-262` |
| **scroll into view fallback** | JS `scrollIntoViewIfNeeded` after a 400 ms `DOM.scrollIntoViewIfNeeded` timeout | `PageInspector+HitTest.swift:107-139` |
| upload | `DOM.setFileInputFiles` | `BrowserPage+DownloadsAndPDF.swift:52` |

BrowserHub's `fill` is a real click, `cmd+a`, then `Input.insertText`; it refuses `<select>` and
non-text fields instead of synthesizing events (`BH:CDPEngine.swift:173-185`).

## 7. Overlap with BrowserKit

| Concern | Both have | FrolothBrowser only | BrowserHub only |
| --- | --- | --- | --- |
| Engine | CDP over a Chrome with its own profile; `Input.*` clicks with hit testing and covered-element refusal | pipe transport, many sessions, headless/headed relaunch, journal, janitor, `connect` to an existing port | engine abstraction (`BrowserEngine`, `CDPTransport`, `BrowserHost` in `BH:CDPEngine.swift:9-51`, `BH:BrowserTool.swift:7-12`) for `apple_events` and `extension`; owned-port adoption checks |
| Page model | isolated world, numbered elements | accessibility-tree snapshot with normalizer, token budget, generations, `@eN`/`@fN` refs, OOPIF frames, target grammar (`css=`, `text=`, `role=`) | page script in the isolated world, up to 500 elements, delta pages |
| Actions | open, navigate, back/forward/reload, tabs, click, fill, key, wait, screenshot, network, cookies | type, hover, select, drag, scroll, upload, PDF, dialogs, cookie/storage writes, downloads, HAR, routes, emulation, tracing, record/replay, gate detection | `response_body`, `js` limited to the isolated world, `console` refused |
| Coordination | daemon owns state | person/agent control lease, takeover, `wait --for human-done` | cross-agent FIFO queue and session identity |
| Front ends | CLI and MCP | 70 fine-grained MCP tools, terminal browser (`tui`) with reader, semantic and pixel views on TerminalUI | one `browser` tool (mac-cu contract), menu bar app planned (BH-5) |
| Verification | swift-testing | 699 tests including headless Chrome and E2E suites | `signals.html` automation-signal score per engine |

## 8. Conflicts to resolve

1. `Runtime.enable` on every attach (console and exceptions depend on it).
2. Main-world execution for ref resolution, actionability, page summary, waits and `eval`.
3. Synthetic events for `<select>`, date-like inputs, `draggable` drag and the scroll fallback.
4. Third-party packages: `swift-nio` (13 files) and `swift-argument-parser` (23 files). Whether the
   Froloth-owned `TerminalUI` counts as third party is an open question.
5. Headless own-profile Chrome is FrolothBrowser's default; in BrowserHub that class (`devtools`) is
   debugging only. Launch flags `--lang=en-US`, `--password-store=basic` and `--use-mock-keychain` also
   differ from a person's browser.
6. Tool contract: 70 tools against one `browser` tool with 20 actions.
7. Language mode and platforms: Swift 6 strict, macOS 15 and Linux against Swift 5 mode and macOS 26.

## 9. Integration options

| Option | What moves | Cost | Gains | Risks |
| --- | --- | --- | --- | --- |
| **A. Adapter engine** | BrowserHub adds a `froloth` engine that is a JSON-RPC client of `froloth-browserd`; FrolothBrowser stays a separate package and daemon | M (adapter about 1–2k lines, mapping 20 actions plus new ones) | fastest; FrolothBrowser keeps its tests, TUI and Linux | two daemons and two queues; NIO and the core-rule conflicts (section 8) stay in the shipped product unless fixed in FrolothBrowser first; users install two tools |
| **B. Layered port into BrowserKit (recommended)** | Pure layers (`ABCore` AX snapshot, normalizer, refs, target grammar, lease; `ABProtocol` catalog) become BrowserKit targets. Actions and telemetry are rewritten on BrowserKit's `CDPTransport` so `devtools` and the later `extension` engine (`chrome.debugger` is CDP) share them. Conflicts 1–3 are fixed during the port; NIO and ArgumentParser are replaced with Foundation and Darwin. The TUI becomes a BrowserHub front end (`browserctl tui`) | L (pure layers about 8.5k lines mostly reusable; about 12.6k boundary lines in `ABCDP`, `ABChromium`, `ABDaemon`, `ABClient`, `ABTransport` rewritten or dropped; CLI 4k re-parsed by hand) | one daemon, one queue, one contract; every engine gets the snapshot and actions; `signals.html` gates each step | longest path; schema v1 and the 70-tool contract are retired or remapped; Linux support ends |
| **C. Lift and shift** | The whole FrolothBrowser package moves into the BrowserHub repository as extra targets, unchanged | M to move, L to reconcile | keeps every feature and test immediately | breaks BrowserHub's zero-dependency rule unless the owner changes it; two daemons inside one repository; conflicts 1–3 remain |

Rough order for option B, each step a BH-n style PR with `signals.html` and the existing tests:
1. Snapshot: AX-tree snapshot, normalizer and refs over `CDPTransport`, isolated world only.
2. Trusted actions: type, hover, scroll, upload, keyboard-only select, trusted drag; refuse what cannot be
   done with trusted input.
3. Session model: named sessions and profiles, headless/headed, journal, janitor, `connect`.
4. Telemetry without `Runtime.enable` (`Log.enable`, `Network.*`; console refused or via the `extension`
   engine), downloads, dialogs, PDF, storage.
5. Control lease and human takeover merged with the FIFO queue.
6. `browserctl tui` on TerminalUI, after the dependency question is settled.

## 10. Decisions needed from the owner

1. Option A, B or C.
2. Whether `TerminalUI` (Froloth-owned) may be a BrowserHub dependency, or the TUI ships as a separate
   front end.
3. Whether the headless own-profile engine stays a first-class engine in BrowserHub or remains
   debugging-only, and what that means for FrolothBrowser's headless default.
4. Whether the `browser` tool contract grows (new actions and arguments) or a second tool is added for
   features such as routes, emulation, tracing and takeover.
5. What happens to schema v1, the `froloth-browser` name and Linux support.
