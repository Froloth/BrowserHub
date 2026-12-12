# BrowserHub Integration Inventory

Status: input for the owner's integration decision, 2026-12-12. Final state set by the owner: the
FrolothBrowser workspace disappears and everything is merged into BrowserHub. FrolothBrowser's code, tests,
documentation, Git history and release artifacts (the `froloth-browser` and `froloth-browserd` binary
names, schema v1, the MCP tool names) move to BrowserHub; then `Froloth/FrolothBrowser` is archived and
its local checkout and Paseo workspace are removed. New features, including Chrome-parity work, are built
in BrowserHub after the merge.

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
   Per-target language modes can coexist in one package; Linux support ends at the merge because
   BrowserHub is Mac-only.
8. License: FrolothBrowser has no license file; BrowserHub is GPL-3.0. Imported code becomes GPL-3.0.

## 9. Integration options

Every option ends in the same state: one BrowserHub repository and package, FrolothBrowser's history
inside it, `Froloth/FrolothBrowser` archived, and the local checkout and Paseo workspace removed. The
options differ in where the core-rule and dependency fixes happen and how long two daemons coexist.

### Common parts

**History import.** `git filter-repo` is not installed on this Mac (install it with Homebrew or pip
before the import). On a fresh clone of FrolothBrowser:

- Rename the root files that collide with BrowserHub (`README.md`, `AGENTS.md`, `Package.swift`,
  `.gitignore`) and the FrolothBrowser-only root documents (`CLAUDE.md`, `DESIGN.md`, `PRODUCT.md`) into
  `docs/froloth-browser/` with `--path-rename`; move `docs/` to `docs/froloth-browser/` as well.
- `Sources/`, `Tests/` and `scripts/` keep their paths: no target, test or script name collides
  (FrolothBrowser targets are `AB*`, `froloth-browser*`, `ab-fake-browser`; BrowserHub's are `BrowserKit`,
  `browserctl`). `Tests/Fixtures/` has no file name in common (FrolothBrowser: `schema-v1.json`,
  `login*.snap`, `login-raw-snapshot.json`; BrowserHub: `page.html`, `queue.html`, `signals.html`), so test
  code that finds fixtures through `#filePath` keeps working.
- Drop `.design-env/`, `.agents/` and `FrolothBrowser.xcworkspace/`, or move them under
  `docs/froloth-browser/` if the owner wants them kept.
- Prefix the tags with `--tag-rename '':'froloth-browser-'` (`v0.1.0` becomes `froloth-browser-v0.1.0`).
- Merge into BrowserHub with `git merge --allow-unrelated-histories` in one PR that also writes the
  combined `Package.swift`, `.gitignore`, CI workflow and SwiftLint configuration.

Verification: the imported commit count is 59 plus the commits made before the import, `git log
--follow` on a moved file reaches its first FrolothBrowser commit, the renamed tags exist, and the full
test suite of both projects runs in BrowserHub's CI. `git subtree add` is the fallback when
`filter-repo` cannot be used; it keeps the history, but `git log --follow` and blame work less well
across its merge.

**Names and compatibility.** The end state is one executable, `browserctl`:

- `froloth-browserd` is absorbed by `browserctl daemon`.
- `froloth-browser` remains for one deprecation release as a second product name (a symlink or a small
  executable that dispatches on `argv[0]`) mapping the old commands to `browserctl` subcommands.
- The MCP `browser` tool keeps the mac-cu contract and gains the FrolothBrowser actions that pass the core
  rule. The 70 frozen tool names stay available for the deprecation release behind
  `browserctl mcp --tools froloth-v1`.
- `schema-v1.json` stays as a frozen compatibility fixture. Its test checks the compatibility layer,
  and `browserctl` gets its own schema.
- `FROLOTH_BROWSER_*` environment variables are read as aliases. Named profiles under the old home move to
  BrowserHub's home on first run, with the old directory left in place until the user removes it.

**TerminalUI.** BrowserHub forbids third-party libraries. The options are:

- The owner declares Froloth-owned packages first party. `browserctl tui` then depends on
  `Froloth/TerminalUI` by URL and tag (`from: "0.2.2"`), and local development uses an environment
  override, never a committed relative path.
- TerminalUI moves into BrowserHub as well.

The first option keeps TerminalUI usable by other projects and is recommended.

**Core-rule fixes in FrolothBrowser code** (paths under `Sources/ABChromium/`):

| Fix | Where | Replacement |
| --- | --- | --- |
| Stop `Runtime.enable` | `BrowserPage+Attachment.swift:68,150`; console and exceptions in `BrowserPage+Telemetry.swift:64,183,192` | No `Runtime.enable`; `console list` refused on owned Chrome as in BrowserHub `devtools`; keep `Log.enable` and `Network.*` |
| Resolve refs in the isolated world | `TargetResolver.swift:97`, `SelectorResolver.swift:45-48` | `DOM.resolveNode` with the isolated world's `executionContextId`, so actionability, fill, value, html and attribute scripts run there |
| Move other main-world reads | `PageInspector+HitTest.swift:59-139`, `BrowserPage+Attachment.swift:128,230-264`, `PageWaiter.swift:64,137`, `BrowserPage+ImageRects.swift:29`, `BrowserPage+Control.swift:28,51,207` | Isolated-world evaluation (the DOM, `location` and `document.title` are visible there) |
| `eval` and `wait --fn` | `BrowserPage.swift:265`, `PageWaiter.swift:137` | Isolated world only, the same contract as BrowserHub `js` |
| Synthetic events for `<select>` and date-like inputs | `ActionExecutor.swift:141,208-238`, `ActionExecutor+Advanced.swift:13-39` | Keyboard input through `Input.*` (focus, type or arrow keys, Enter), or refusal where that cannot work |
| Synthetic `DragEvent` | `ActionExecutor+Drag.swift:73-106` | `Input.setInterceptDrags` and `Input.dispatchDragEvent`, or refusal |
| JS scroll fallback | `PageInspector+HitTest.swift:107-139` | `Input.dispatchMouseEvent` wheel, or failure |
| Download behaviour on `connect` | `BrowserDownloads.swift:42` via `SessionManager+Connect.swift:60` | Leave an attached browser's settings alone |
| Detectable opt-in features | `Fetch.enable`, `Emulation.*` (`BrowserPage+InterceptionAndEmulation.swift:57,107,123`) | Owned Chrome only, documented as detectable, never on user-browser engines |
| Launch flags | `ChromiumLauncher.swift:41-64` (`--lang=en-US`, `--password-store=basic`, `--use-mock-keychain`) | Measure with `signals.html` first, then keep only what the owner accepts |

Verification for every fix: `signals.html` on the owned Chrome scores at most 1 (`navigator.webdriver`,
the `devtools` exception), and a unit test records the CDP methods sent (no `Runtime.enable`, no
main-world `Runtime.evaluate` or `callFunctionOn`).

### Option A — clean in place, then merge one package (recommended)

The core-rule fixes and the removal of `swift-nio` and `swift-argument-parser` are done in the
FrolothBrowser repository first, as the last work there. The history of those fixes moves along. The
import then lands in BrowserHub's root package without any exception to its rules.

| Step | Where | Size | Verification |
| --- | --- | --- | --- |
| A1. Core-rule fixes (table above) | FrolothBrowser | M–L | 699 tests updated and green; `signals.html` ≤ 1 against the owned Chrome; CDP method log test |
| A2. Replace NIO (13 files in `ABTransport`, `ABCDP`, `ABChromium`, `ABDaemon`, `ABClient`, `ABFixtureServer`, CLI) with Foundation and Darwin (pipes through `FileHandle` or `DispatchIO`, the Unix socket server as in BrowserHub's `Daemon.swift`, `URLSessionWebSocketTask` for `connect`); replace ArgumentParser (23 files) with a hand-written parser | FrolothBrowser | L | `Package.resolved` gone, no `dependencies:` except TerminalUI; tests green; `scripts/measure-cli-latency.sh` p50 within 20% of today |
| A3. History import and one `Package.swift` (FrolothBrowser targets keep Swift 6 settings per target; platform macOS 26; Linux CI dropped) | BrowserHub | M | Common history checks; BrowserHub 30 tests and FrolothBrowser 699 tests in one CI; `froloth-browser`, `froloth-browserd`, `browserctl` all built |
| A4. One daemon: `ABChromium` conforms to BrowserKit's `BrowserEngine`/`CDPTransport`; `browserctl daemon` owns sessions, profiles, the FIFO queue and the control lease; `froloth-browserd` removed | BrowserHub | L | BH-2 coordination tests and `scripts/mcp-sessions-check.py`; FrolothBrowser daemon and E2E tests through `browserctl` |
| A5. One surface: `browserctl` subcommands, `froloth-browser` shim, extended `browser` tool, `--tools froloth-v1`, schema v1 test against the shim, home migration | BrowserHub | M | `scripts/check-mcp-tools.py` unchanged for `browser`; `schema-v1.json` byte for byte through the shim; E2E suites run through the shim |
| A6. `browserctl tui` on TerminalUI | BrowserHub | M | `ABTUITests` and PTY E2E tests |
| A7. Release and archive (below) | both | S | Archive checks (below) |

### Option B — nested package, then dissolve

The history is imported as is into a subdirectory (`git filter-repo --to-subdirectory-filter
FrolothBrowser`, then an unrelated-histories merge). There `FrolothBrowser/` stays a separate SwiftPM
package with its own dependencies and CI job. BrowserKit gets an adapter engine that is a JSON-RPC client
of `froloth-browserd`, so `browserctl` can use FrolothBrowser features at once. The nested package is then
dissolved module by module into the root package (`git mv`, which keeps blame) after each module passes
the core rule and drops NIO. The adapter is deleted with the nested package.

| Step | Size | Verification |
| --- | --- | --- |
| B1. Import into `FrolothBrowser/` (owner exception: the nested package keeps NIO and ArgumentParser until B4) | S–M | History checks; nested package CI with 699 tests; BrowserKit unchanged |
| B2. Adapter engine in BrowserKit (about 1–2k lines, discarded later) | M | Adapter tests; `signals.html` through the adapter |
| B3. Core-rule fixes inside the nested package | M–L | As in A1 |
| B4. Dependency removal inside the nested package | L | As in A2 |
| B5. Dissolve into the root package, merge daemons and surfaces, `browserctl tui` | L | As in A4–A6; nested directory and adapter gone |
| B6. Release and archive | S | Archive checks |

Compared with A: FrolothBrowser is reachable from `browserctl` sooner, but BrowserHub temporarily holds
third-party code and two daemons, and the adapter is throw-away work.

### Option C — rewrite-port into BrowserKit

The history is imported into a directory that is not built (`git filter-repo --to-subdirectory-filter
Legacy/FrolothBrowser`). BrowserKit is then extended layer by layer:

- Pure files that survive unchanged are moved with `git mv`: `ABCore` snapshot normalizer, refs, target
  grammar and control lease, plus `ABProtocol` catalog parts and `ABTUI`.
- Boundary code is rewritten on BrowserKit's `CDPTransport`: CDP, launching, actions, telemetry and the
  daemon.

Each layer's tests are ported with it. `Legacy/` is deleted at the end; its history stays in the log.

| Step | Size | Verification |
| --- | --- | --- |
| C1. Import into `Legacy/FrolothBrowser/` (not in `Package.swift`) | S | History checks |
| C2. Snapshot layer (AX tree, normalizer, refs) over `CDPTransport`, isolated world only | L | Ported `ABCoreTests` snapshot tests; `signals.html` |
| C3. Trusted actions and waits | L | Ported action tests; `signals.html` |
| C4. Sessions, profiles, journal, janitor, `connect`, downloads, dialogs, storage, PDF | L | Ported daemon and Chromium tests |
| C5. Surface, shim, schema v1 compatibility, `browserctl tui` | M–L | As in A5–A6 |
| C6. Delete `Legacy/`, release and archive | S | Archive checks |

Compared with A: the result is the cleanest and BrowserHub never contains rule-breaking code, but it is
the longest path. Untested gaps can open between layers, and the `devtools` and later `extension` engines
benefit only as each layer lands.

### Release and archive (last step of every option)

1. Release BrowserHub with `browserctl` and the `froloth-browser` shim. Release notes list the renamed
   commands, the `--tools froloth-v1` window and the home migration.
2. A final FrolothBrowser commit replaces the README with a pointer to BrowserHub. The FrolothBrowser
   GitHub releases stay as they are.
3. Archive: `gh repo archive Froloth/FrolothBrowser`.
4. Remove the Paseo workspace and the local checkout.
5. Update the workspace guide (`../AGENTS.md`) and the coordinating session's handoff.

Archive checks:

- `gh repo view Froloth/FrolothBrowser --json isArchived` is `true`.
- No Paseo workspace points at the old path.
- A search of the other Froloth repositories finds no `FrolothBrowser` path dependency.
- The installed `froloth-browser` in `~/.local/bin` is replaced by the BrowserHub build.

## 10. Decisions needed from the owner

1. Option A, B or C (A recommended: BrowserHub never needs an exception to its rules, and the 699
   existing tests guard every step).
2. Whether Froloth-owned packages count as first party, so that `browserctl tui` may depend on TerminalUI.
3. Whether the headless own-profile engine becomes a first-class BrowserHub engine or stays
   debugging-only like `devtools`, and therefore what `browserctl` does by default.
4. Whether the `browser` tool contract grows with new actions, and how long `--tools froloth-v1` and the
   `froloth-browser` shim live.
5. Relicensing FrolothBrowser code under GPL-3.0, and whether `.design-env/` and the design drafts move.
