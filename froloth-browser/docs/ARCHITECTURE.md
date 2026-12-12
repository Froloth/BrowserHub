# Architecture

This document is the approved architecture of the automated Chrome commands of `browserctl` (formerly the `froloth-browser` executable, removed in BH-7.4b). It resolves the open decisions listed in
[VISION.md](VISION.md). The decisions themselves are recorded in [adr/](adr/).

Each section says what is **implemented** (Phase 1, milestones M1.0 to M1.4, and Phase 2 milestones M2.0 and M2.1) and what is **planned**.
Statements about Chrome are either measured (see [Measurements](#measurements)) or marked as not measured.

## Summary

| Axis | Decision |
| --- | --- |
| Engine | Chromium over CDP is the only backend. Core models contain no CDP types. A `BrowserEngine` protocol is extracted only when a second adapter is built. |
| CDP transport | `--remote-debugging-pipe` (descriptors 3 and 4) by default. WebSocket is used only to attach to an external browser (Phase 3). |
| Topology | Thin CLI (`browserctl <command>`) and the BrowserHub daemon `browserctl daemon` (BH-7.3 replaced `froloth-browserd`), JSON-RPC 2.0 over a Unix domain socket, one JSON document per line. One session owns one Chrome process and one profile directory. |
| Snapshot | CDP accessibility tree, a pure normalizer, then `@eN` refs. A ref is keyed by frame document and `backendDOMNodeId`, is issued only when a snapshot is delivered, and dies on main-frame navigation. |
| TUI | Native Swift 6 `@TUIBuilder` declarative views over a Loom-style reactive `SlotStore`, LIS list anchoring, and an off-thread `TUIRenderActor` pipeline ([ADR 0006](adr/0006-loom-inspired-async-declarative-tui.md)). Human takeover works inside the terminal first; relaunching a headed window is the fallback. |
| Dependencies | `swift-argument-parser` and `swift-nio`. |
| Platforms | macOS 26 (BrowserHub root package, since BH-7.3). Linux support ended when the targets moved into the root package. |

## 1. Browser engine

`ABCore` and `ABProtocol` must not reference CDP types. CDP knowledge lives in `ABCDP` (protocol) and
`ABChromium` (launching and driving). When a second adapter is funded, the engine protocol is extracted
from the public surface of `ABChromium`. Candidates, in order: WebDriver BiDi, then `WKWebView`.

| Criterion | Chromium CDP | `WKWebView` |
| --- | --- | --- |
| Real-web parity | Highest | WebKit-specific differences |
| Headless and headed | Same binary (`--headless=new`); switching needs a relaunch | No true headless; needs an offscreen window and an AppKit run loop |
| Network interception | `Network` and `Fetch` domains, response bodies | No public API for http/https interception |
| Accessibility tree | `Accessibility.getFullAXTree` with DOM node ids | No public API to read it from outside the page |
| Trusted input | `Input.*` produces trusted events | Script-dispatched events are untrusted |
| Cross-site frames | Separate targets driven through auto-attached sessions | Frame-targeted script evaluation only |
| Portability | macOS and Linux | macOS only |
| Daemon constraints | Out-of-process engine; no main-thread requirement | Every call on the main thread |

### Transport

The daemon starts Chrome with `posix_spawn`, maps one pipe to descriptor 3 (commands) and one to
descriptor 4 (messages), and frames messages with a NUL byte. No TCP port is opened, so no other local
process can drive the browser. `CDPTransport` is a protocol because the scripted in-memory transport is
needed for tests from the start.

### Browser binary and profile

- Lookup order: explicit path, `BROWSERHUB_AUTOMATED_CHROME`, then system locations (Chrome for Testing, Chrome,
  Chromium, Edge on macOS; `google-chrome`, `google-chrome-stable`, `chromium`, `chromium-browser` on
  `PATH` on Linux). An explicit or environment path that is not executable is an error and does not fall
  through. **Implemented.**
- The daemon always passes its own `--user-data-dir`. It must not drive the user's everyday browser profile.
- No flag hides automation from web pages. `--no-sandbox` is never added by default. **Implemented, tested.**
- Managed download of a pinned Chrome for Testing (`froloth-browser install`) is planned for Phase 2.

### Headless and headed

Chrome cannot change mode while running. Switching relaunches the browser on the same profile and carries
over cookies (`Storage.getCookies` / `Storage.setCookies`, including session cookies) and tab URLs.
In-page script state and half-filled forms are lost. For that reason human takeover prefers the terminal
(section 4). **Planned for Phase 2.**

## 2. Process and session topology

```
browserctl <command> ─┐
browserctl tui       ─┼─ Unix socket · JSON-RPC 2.0 · NDJSON ─▶ browserctl daemon ─┬─ pipe ─▶ Chrome (session A)
browserctl browser   ─┘  (engine automated_chrome, in the daemon)                  └─ pipe ─▶ Chrome (session B)
browserctl, browserctl mcp ── same socket · BrowserKit NDJSON ──▶ (same daemon)
```

Since BH-7.3 one daemon serves both protocols. BrowserKit's accept loop peeks at the first line of each
connection; a line with a `"jsonrpc"` key hands the socket to the `HubDaemon` extension, which adopts it into
NIO (`ClientBootstrap.withConnectedSocket`) and serves it with the JSON-RPC router below. BrowserKit itself
does not depend on NIO.

Write turns: a mutating command takes the BrowserKit FIFO resource `browser:automated_chrome/<session>`
before it runs and gives it back after. The holder is the connection's peer process (`LOCAL_PEERPID`) plus
the `agent`, `agentSession` and `project` fields of `hello`. A command that cannot get its turn in 15 seconds
fails with `busy` (exit code 8, retryable). Control-lease commands, human input, `daemon.stop` and
`download.wait` do not queue.

### Daemon lifecycle (implemented)

- The client starts only the `browserctl` that sits next to it (`browserctl daemon`); `PATH` is not searched.
- One daemon per home directory. It holds `daemon.lock` (`flock`) in the home for its whole life.
- Auto-start: a failed connect makes the client take `run/daemon.start.lock`, spawn the daemon in a new
  session with stdio redirected to `logs/daemon.log`, and poll the socket. Only one client starts it.
- Read-only commands (`daemon status`, `session list`) and `daemon stop` never start a daemon.
- Handshake: the first request on a connection must be `hello`. It carries the protocol version. The
  reply carries the daemon's build identity (version, binary size, binary modification time). A client
  that finds a daemon from another build stops it when it has no sessions and starts its own; otherwise
  the command fails with `protocol_mismatch` (exit code 10).
- `daemon stop` returns only after the daemon has closed every browser and released its instance lock.
- Shutdown: `SIGTERM`, `SIGINT`, `daemon.stop`, or 60 seconds with no session and no client
  (`BROWSERHUB_DAEMON_IDLE_SECONDS`, 1 to 86400). The daemon closes every session, then removes the socket.
- A client that starts a daemon watches it: if the daemon exits before its socket answers, the command
  fails at once with `daemon_unreachable` and points at `logs/daemon.log`.
- A starting daemon waits up to ten seconds for the instance lock, so it can follow one that is shutting down.
- A starting daemon runs the janitor before it listens (see Crash recovery).
- A session is closed after 30 minutes without a command (`BROWSERHUB_SESSION_IDLE_SECONDS`, 1 to
  86400). `session open` and every `page.*` and `tab.*` command reset the session idle timer; `open`
  auto-starts the daemon and opens the session if needed, while other `page.*` and `tab.*` commands require
  an open session (`session_not_found`, exit code 8).

### Sessions and profiles

| Concept | Definition | State |
| --- | --- | --- |
| Session | A live automation context, named by `--session` (default `default`, or `BROWSERHUB_SESSION`) | Implemented |
| Ephemeral session | Uses `sessions/<id>/profile`; the directory is deleted when the session closes | Implemented |
| Profile | A persistent identity in `profiles/<name>/`, selected with `session open --profile`. It stays when its session closes. | Implemented |

- Session names are validated: 1 to 64 characters from `A-Z a-z 0-9 . _ -`, not starting with a dot.
- Two concurrent opens of the same session start one browser.
- Opening a session whose browser has exited (`crashed`) starts a new browser.
- Profile names follow the rules of session names.
- Two sessions must not use the same named profile; the second fails with `profile_in_use` (exit code 8).
- `session open` without `--profile` reuses a running session whatever its profile. With a profile that
  differs from the running session's, it fails with `invalid_arguments` instead of reusing it silently.
- A session that is closing still owns its name and its profile: an open of either waits for the close.
- Browser contexts are not used for isolation: they cannot express persistent profiles and share one process.

### Directories and socket

- Home: `BROWSERHUB_HOME`, else `~/Library/Application Support/BrowserHub`.
- Retired names: `FROLOTH_BROWSER_HOME`, `FROLOTH_BROWSER_SOCKET`, `FROLOTH_BROWSER_DAEMON_IDLE_SECONDS` and
  `FROLOTH_BROWSER_SESSION_IDLE_SECONDS` are not read. If one is set, the command fails with
  `invalid_arguments` and names its replacement.
- Profile copy (default home only; a home chosen with `BROWSERHUB_HOME` never takes the person's profiles): on
  its first start the daemon copies each named profile of the old home
  (`~/Library/Application Support/froloth-browser/profiles/`) that the new home lacks. The old folder stays.
  While an old `froloth-browserd` still holds `run/daemon.instance.lock` there, nothing is copied, and a
  session that asks for such a profile fails with `profile_in_use` and a hint to stop the old daemon.
- Layout: `daemon.sock` and `daemon.lock` (shared with BrowserKit), `run/` (start lock), `logs/`, `artifacts/<id>/` (default screenshots that survive session
  close), `sessions/<id>/` (`browser.json`, `browser.log`, and the profile of a session without a named
  one), `profiles/<name>/`.
- Every directory is created with mode `0700`; the socket has mode `0600`. **Implemented.**
- The socket path is `<home>/daemon.sock` and is checked against the platform limit (103 bytes on macOS).
  **Implemented, tested.**
- BrowserKit's accept loop checks the peer uid of each connection (`getpeereid`) before any protocol.

### Crash recovery

| Event | Detection | Behaviour | State |
| --- | --- | --- | --- |
| Chrome exits | `waitpid` on a dedicated thread | Session becomes `crashed`; the next `session open` starts a new browser. A failed action must never be replayed automatically. | Implemented, tested |
| Renderer crash | `Inspector.targetCrashed` | Only that tab is marked crashed; `reload` recovers it | Planned |
| Daemon dies | Client connect fails | Chrome exits because its pipe closes (see below). The next command that needs a daemon starts one over the stale socket; its janitor kills a browser that is still there. | Implemented, tested |
| Client dies | Socket end-of-file | A running action finishes; subscriptions are dropped | Implemented, not covered by a test |

Chrome does exit when its debugging pipe closes, but not always quickly. Measured with Chrome 159: 0.1 to
0.7 seconds when the browser had been up for three seconds, and 3 to 9 seconds when the pipe closed right
after startup, with one trial that took more than 29 seconds. A daemon that restarts onto a persistent profile within that
window would find the profile in use.

The **janitor** (implemented) closes that gap. When a browser has started, the daemon writes its pid and
start time to `sessions/<id>/browser.json`. A starting daemon holds the instance lock and has no session
yet, so every session directory it finds is a leftover: it kills the recorded browser's process group if
a process with that pid and that start time still exists, waits up to five seconds for it to go, and
removes the directory. The start time keeps it from killing an unrelated process that got the same pid.
Sessions do not outlive their daemon until the session journal exists (Phase 2).

Limits of the janitor: a browser left by a daemon that died between spawning it and writing the record is
not found, and nothing kills a leftover until the next command starts a daemon. Both cases rely on the
browser exiting when its pipe closes. A supervisor process per browser would close them; it is not built
(decision: janitor only, see Open items). Measured with Chrome 159 (verified in
`LoginAndCommandsEndToEndTests`): leftover `SingletonLock`, `SingletonCookie`, and `SingletonSocket`
symlinks after `SIGKILL` do not block the next Chrome launch on the same named profile, so the janitor
does not touch files inside a profile.

On macOS the browser needs a logged-in desktop session, in headless mode too. Measured with Chrome 159:
after the login session ended, every launch aborted in `HIServices _RegisterApplication` (`SIGABRT`). The
launcher reports this as `engine_error` (exit code 9) with a hint. Whether `chrome-headless-shell` avoids
the requirement is not measured.

The session journal (`sessions/<id>/state.json`: profile, launch options, last tab URLs; never cookies or
page content) and `session resume` are planned for Phase 2.

## 3. Snapshot and action protocol

State: `SnapshotCollector`, `ActionPlanner`, `ActionExecutor`, `snapshot`, and all 13 Phase 1 page commands
are **implemented** and verified against Chrome 159 (launched with `--lang=en-US` and `--accept-lang=en-US`
for locale-independent control labels), alongside the pure normalizer, ref table, and renderers in `ABCore`.
Recorded Chrome 159 login snapshots are checked against golden fixtures byte for byte.

### Snapshot pipeline

1. **Collect** (`SnapshotCollector` in `ABChromium`, implemented): attach to every frame with
   `Target.setAutoAttach {flatten: true}`, read `Accessibility.getFullAXTree` per frame and resolve child
   frame owners via `DOM.getFrameOwner`, mark protected password fields via `DOM.describeNode(backendNodeId:)`
   on candidate `textbox`/`searchbox` nodes, and emit a `RawSnapshot`: one `RawFrame` per frame, each with
   its `RawAXNode` values and, for a child frame, the key of the `iframe` element that owns it.
2. **Normalize** (`SnapshotNormalizer`, pure, implemented).
3. **Assign refs** (`RefTable`, pure, implemented).
4. **Render** (`SnapshotRenderer`, pure, implemented): compact text or JSON.

```
# snapshot gen=7 tab=t1 url=https://example.test/login title="Sign in"
- heading "Sign in" [level=1]
- textbox "Email" @e1
- textbox "Password" @e2 [password]
- checkbox "Remember me" @e3 [checked]
- button "Continue" @e4
- iframe "Payment" @f1:
  - textbox "Card number" @e5
```

The same DOM must give the same bytes: document order, no timestamps in the body, normalized whitespace.
The order in which the engine reports nodes and frames does not change the output.

### Normalization rules (implemented)

The adapter passes roles in lower case and maps two of them: the root of a frame is `document` and a run
of static text is `text`. All other roles keep the engine's or ARIA's name. `ABCore` knows no CDP type.

| Rule | Content |
| --- | --- |
| Ignored nodes; `generic`, `none`, `presentation`, `labeltext`, `iframepresentational`, `menulistpopup` | Removed. Their content moves up to the parent. A focusable `generic` is kept, because a user acts on it. |
| `inlinetextbox`, `listmarker` | Dropped with their content |
| Text | `text` nodes that follow each other under one parent become one node; a `linebreak` between them is a space. Text from different parents is not merged, because nothing says whether a space belongs between. |
| Repeated names | Text is removed when it only repeats the name of its parent or of the node next to it (a label and its field) |
| Empty nodes | A node with no name, no value and no content is removed unless a user acts on it or it is an `iframe` |
| Wrappers | An unnamed `paragraph`, `group` or `listitem` with no state and exactly one child is replaced by that child |
| Frames | The content of a child frame replaces the content of the `iframe` node that owns it, at any depth. A frame whose owner is not in the tree is not emitted. |
| Values | Emitted for any node that has one (with duplicate UA shadow-text value children stripped on non-protected `textbox`/`searchbox` nodes), except a protected (password) field, which drops its children and shows only `password` and `filled` |
| States | `password`, `filled`, `checked` or `mixed`, `pressed`, `selected`, `expanded` or `collapsed`, `disabled`, `readonly`, `required`, `invalid`, `focused`, in this order |
| Names | Cut to 80 characters with `…` (configurable). Text nodes are not cut. |
| Malformed input | Every node and every frame is emitted at most once, so trees and frames that contain themselves end |

The interactive view is a filter over that tree. It keeps nodes a user acts on (an interactive role, or
focusable), headings, messages (`alert`, `alertdialog`, `status`) with their text, landmarks and `dialog`
when they contain something kept, and named `form`, `group`, `radiogroup`, `menu`, `menubar`, `tablist`,
`tabpanel` and `toolbar` nodes when they contain something kept. Unnamed `form` wrappers are unwrapped in
interactive mode. Other text is dropped.

Page text is untrusted. Whitespace of every kind becomes one space and control characters are removed, so
page text cannot add a line to a snapshot or send an escape sequence to a terminal. Quotes and backslashes
are escaped in the text form.

The JSON form has `generation`, `tab`, `url`, `title` and `nodes`; a node has `role` and, when present,
`name`, `ref`, `value`, `level`, `states` and `children`. Budgeted snapshots add, only when set,
`markdown`, `omittedNodes`, `omittedHint` and `diff` on the snapshot and `omittedChildren` and
`omittedHint` on a node, so a plain snapshot keeps its wire form byte for byte.

A run of text keeps the DOM identity of its first text node (or of its parent) in `key`. The key is not
encoded and gets no ref; it lets `text=` targets resolve to the element that holds the text.

Measured facts the collector and executor rely on (Chrome 159, asserted by `ChromiumIntegrationTests` and
`PageIntegrationTests`):

- Frame roots arrive as `RootWebArea`/`WebArea` (mapped to `document`) and static text runs arrive as
  `StaticText` (mapped to `text`); `<select>` menus emit a `MenuListPopup` container (`menulistpopup`,
  transparent), unnamed `<form>` emits `form`, and `<input type="date">`, `<input type="color">`, and
  `<summary>` emit `date`, `colorwell`, and `disclosuretriangle` (all interactive).
- `Accessibility.getFullAXTree` carries no password property, so `SnapshotCollector` checks
  `DOM.describeNode(backendNodeId:)` on non-ignored `textbox`/`searchbox` candidates (which works inside
  closed shadow roots); `SnapshotNormalizer` strips UA shadow children and redacts values on protected
  nodes, and `get value` rejects protected nodes with `policy_blocked` (exit code 6).
- Nodes inside open and closed shadow roots appear in the tree with a `backendDOMNodeId`.
- The tree of a frame stops at frame boundaries. A same-site child frame is read with the `frameId`
  parameter on the page session.
- A cross-site frame is not in the page's `Page.getFrameTree`. It is a separate `iframe` target, reported
  by `Target.attachedToTarget` on the page session, and is read through its own session.
  `DOM.getFrameOwner(frameId:)` on the parent session returns `{backendNodeId}` for both same-site and
  cross-site OOPIFs.

### Refs

| Rule | Content |
| --- | --- |
| Key | Frame document (`frameId` and `loaderId`) and `backendDOMNodeId` |
| Issued | Only when a `snapshot` response is delivered |
| Stability | Within one document generation a node keeps its `@eN`. New nodes get the next number. Numbers are not reused within a generation. |
| Main-frame navigation | Generation increases, the table is cleared, numbering restarts at 1. Same-document navigation (`pushState`) does not count. |
| Child-frame navigation | Only refs inside that frame are invalidated |
| DOM mutation | No eager invalidation. A ref is checked when used (`DOM.resolveNode` and connectedness); failure is `stale_ref` (exit code 4). |
| Changed identity | The role and name of the latest delivery are stored. Planned: a large change at use time adds a `ref_changed` warning. |
| Strict mode | A caller can pin the generation; a mismatch is `stale_ref`. Implemented on `click`, `fill`, `type`, `press`, and `get` via `--gen <n>`. |
| Eligibility | A node gets `@eN` when a user acts on it and the engine reported its DOM node. An `iframe` node gets `@fN`. |

After a navigation the table stays empty until a new snapshot is delivered, so an old `@e3` can never
point at a different element on the new page.

Element refs are unique across all frames of a tab. The daemon maps a ref to a CDP session and node id, so
agents never switch frames. `@fN` refs name frames for `snapshot --scope`.

### Target grammar (implemented)

| Form | Meaning |
| --- | --- |
| `@eN` | An element ref from a delivered snapshot |
| `css=<selector>` | `document.querySelector` in the main frame |
| `text=<text>` | Case-insensitive substring of a node's name or text run. Whitespace is normalized. |
| `text="<text>"` or `text='<text>'` | Whole name equal to the text. `\"`, `\'` and `\\` are the only escapes. |
| `role=<role>` | Lower-case role as the snapshot prints it, followed by optional clauses in any order |
| `[name="…"]` / `[name=…]` | Quoted: whole name, exact. Unquoted: case-insensitive substring. |
| `[exact=true\|false]` | Overrides the default of `name`; needs `name` |
| `[level=N]` | Heading level, from 1 |

Unclosed quotes or brackets, unknown or repeated keys, empty text and trailing characters are
`invalid_arguments` (exit 2). Every target has a canonical text form (`ActionTarget.description`) that
parses back to the same target, and the wire form of a target is that text.

`text=` and `role=` are matched by the pure `SelectorMatcher` against a fresh full-mode snapshot of every
frame (main document, same-site frames, cross-site frames and closed shadow roots); collecting it does not
touch the ref table. `role=` returns every match in document order. `text=` returns the innermost match:
when a descendant of a node matches, only the descendant is returned. Password values are never matched,
because the normalizer never keeps them. An action uses the first match. A match on a text run resolves to
its parent element (`parentElement`, or the shadow host for text directly in a shadow root), and the
element must be connected. `get count` counts matches. The design follows a Chrome 159 observation made
before M2.1 and not asserted by a test: `Accessibility.queryAXTree` matches only whole accessible names and
reports `StaticText` matches as DOM text nodes.

### Actions (implemented)

`ActionPlanner` (pure) produces steps and `ActionExecutor` (boundary) runs them: resolve the ref,
`css=…`, `text=…`, or `role=…` target, scroll ancestor frames and the element into view, check
actionability (attached, visible, enabled, stable across two animation frames capped against headless
idle `BeginFrame` throttling, and hit-test via `DOM.getNodeForLocation` plus a main-frame top-owner check
for cross-site iframes to catch overlays), retry until the deadline, dispatch trusted input
(`Input.dispatchMouseEvent` sent directly to the target frame's `sessionID` in frame-local viewport
coordinates with `isTrusted == true`, `Input.insertText` / `Input.dispatchKeyEvent`), wait for
navigation/load settle, and report.

Every page event an action causes comes from the browser. `<select>` options are chosen with the keyboard
(a drop-down takes the option's label as type-ahead) or with clicks on list-box options, and the result is
checked; HTML5 drag-and-drop of a `draggable` source runs the browser's own drag, intercepted with
`Input.setInterceptDrags` and dropped with `Input.dispatchDragEvent`. No script creates or dispatches an
event. `fill` refuses `date`, `time`, `month`, `week`, `datetime-local`, `color`, and `range` inputs,
which have no trusted input that sets the value at once. `DOM.scrollIntoViewIfNeeded` has no script
fallback.

Every action result carries `{url, navigated, generation, domChanged}`. With `--snapshot` the result also
carries the post-action snapshot, which saves a round trip.

A missing target times out as `target_not_found` (exit 4), whereas an existing target that stays
non-actionable until the deadline (such as disabled or obscured) fails with `action_failed` (exit 1).

### Token budget

| Control | Effect |
| --- | --- |
| `--mode interactive` | Interactive elements with minimal landmarks and headings. Default. **Implemented.** |
| `--mode full` | The whole accessibility tree. **Implemented.** |
| `--mode text` | Compact Markdown of the full tree: `#` headings, paragraphs with `[Link]` links, nested `- ` lists, `> [Alert] …` messages and one-line control summaries (`Email: [textbox]`, `[x] Remember me`, `Password: [password, filled]`). No refs are assigned. **Implemented.** |
| `--diff` | Changes since the previous `--diff` or plain snapshot of the same mode in this tab and generation: removed nodes as `- `, new or changed nodes as `+ `, or `diff=unchanged`. Ref-bearing nodes are compared by ref; headings, messages and text by content. Not with `--mode text` or `--scope`. **Implemented.** |
| `--viewport` | Only content visible in the viewport. Containers whose content is visible stay. **Implemented.** |
| `--scope @eN\|@fN`, `--depth N` | Subtree of a delivered ref, looked up before the interactive filter; depth from 1 for top-level nodes. **Implemented.** |
| `--max-tokens N` | Budget of `N * 4` bytes of text output. Tree modes keep the longest run of nodes in document order that fits with its omission lines; Markdown is cut at a line end and ends with `… truncated (increase --max-tokens)`. The header line is never cut. **Implemented.** |

Every cut is counted: on the parent, `… N more (use --scope @e17)` when the parent has a ref, otherwise
`… N more (increase --depth)` or `… N more (increase --max-tokens)`; at the top level,
`… M more (increase --max-tokens)`. Emitted nodes plus all counts equal the nodes before the cut.

Ref commit rule (`SnapshotAssembler`, pure): refs are first assigned on a copy of the table, so that cut
hints name exact refs; depth and token cuts and the diff run on that preview; then only the nodes that are
delivered (`nodes`, or `diff.addedOrChanged`) are committed to the tab's table. Because a token cut keeps a
prefix in document order and a depth cut runs before the preview, the committed numbers equal the preview
numbers. A node that was cut has no ref, so using a guessed ref for it is `stale_ref` (exit 4); `--scope`
on the hinted ref delivers it. The diff baseline drops refs the table does not hold, so a later diff reports
those nodes as new. Baselines are keyed by mode, `--viewport` and `--depth` (`DiffBaselineKey`), so a
filtered diff compares like with like and never replaces the whole-page baseline. A baseline is replaced by
every `--diff` snapshot with its key and by every interactive or full snapshot without a filter or budget
(stored under the mode alone), and all baselines are cleared on main-frame navigation. When `--max-tokens`
cuts a diff, the baseline moves only by the delivered `removed` and `addedOrChanged` entries (for a first
diff, by the delivered nodes), so the next `--diff` reports the rest.

`--viewport` (`ViewportCollector`): with the flag, the collector resolves every non-ignored node of a frame
in the frame's isolated world (`DOM.resolveNode`, pipelined) and measures them in one
`Runtime.callFunctionOn` per frame: the client rect (a `Range` rect for text), clipped by each ancestor
whose `overflow` is not `visible` (crossing shadow roots to their hosts, skipping `html` and `body`) unless a
`position: fixed` element on the way escapes them, and by the frame viewport. An element with
`visibility: hidden` or `collapse`, and text inside one, is not visible, and a node that can no longer be
resolved counts as not visible. Child frames, including
cross-site frames, are placed through their owner's content box (`DOM.getBoxModel`) and clipped by the
owner's visible rect. The main viewport comes from `Page.getLayoutMetrics` (`cssVisualViewport`). Without
the flag no extra engine call is made. Not modeled: absolutely positioned descendants that escape an
`overflow` ancestor that is not their containing block, and CSS transforms and clip paths.

Password values are never emitted by snapshots or `get`.

### CLI contract (implemented)

- Form: `browserctl <command> [--session id] [--json]`.
- With `--json` stdout is exactly one JSON object. Diagnostics go to stderr.

```json
{"command":"session open","data":{"created":true,"session":{"browser":{"headless":true,"pid":10756,"product":"Chrome/159.0.8154.58","protocolVersion":"1.3"},"id":"default","state":"running"}},"ok":true,"v":1}
{"command":"session close","error":{"code":"session_not_found","details":{"session":"nope"},"hint":"run `browserctl session list`","message":"no session named nope","retryable":false},"ok":false,"v":1}
```

- `v` is the schema major version. Within one major version fields are only added. `error.code` is a
  closed set (`ErrorCode`). Keys are sorted, so output is byte-stable.
- Planned: JSON Schemas in `docs/schema/v1/`, and NDJSON event streaming (`events --watch`) with a
  per-session sequence number, `--since`, and an explicit `events.dropped` event.

| Exit code | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Action failed, or an internal error |
| 2 | Usage or argument error |
| 3 | Timeout |
| 4 | Stale ref or target not found |
| 5 | Navigation or network error |
| 6 | Blocked by policy |
| 7 | Human intervention required |
| 8 | Session or profile error |
| 9 | Browser crashed, engine error, or no browser found |
| 10 | Daemon unreachable or version mismatch |
| 130 | Interrupted |

### IPC

JSON-RPC 2.0, one message per line, 16 MiB frame limit checked at the boundary. Errors use JSON-RPC code
`-32000` and carry the full `ABError` in `data`. **Implemented.** Methods today: `hello`, `daemon.status`,
`daemon.stop`, `session.open`, `session.list`, `session.close`, `page.open`, `page.snapshot`, `page.click`,
`page.fill`, `page.type`, `page.press`, `page.wait`, `page.eval`, `page.screenshot`, `page.get`,
`page.back`, `page.forward`, `page.reload`, `tab.list`, `tab.new`, `tab.switch`, `tab.close`.

All 13 `page.*` commands accept an optional `tab` parameter (CLI `--tab <id>`, defaulting to the
session's active tab). `ActionResult` includes an optional `openedTab` field when an action opens a popup
target. Default screenshots use per-tab filenames (`artifacts/<session>/screenshot-<tab>-<n>.png`). When
an active tab closes, active focus falls back in order: the opener tab if still open, the most recently
active tab, or the highest `TabID`. If `tab new <url>` fails to navigate, the created tab is closed and
the previous active tab stays selected; if page script closes every tab, the next command creates a fresh
`about:blank` tab.

`CommandCatalog` in `ABProtocol` describes every method: summary, parameters, and whether it changes
state. **Implemented:** the daemon checks the shape of request params against it before a command runs
(unknown, missing and wrongly typed parameters are `invalid_arguments`), and the CLI takes its help text
from it. Planned: MCP tool schemas and generated documentation from the same table. Large payloads
(screenshots, PDFs, response bodies) are returned as file paths unless `--inline` is given.

### MCP bridge (planned, Phase 3)

`froloth-browser mcp`, a stdio MCP server with one tool per catalog command, was removed in BH-7.4b.
`browserctl mcp` serves BrowserHub's single `browser` tool, whose `automated_chrome` engine runs in the
daemon on the same sessions. `ABMCP` stays as a library only because `browserctl schema` still prints its
tool catalog in the frozen schema v1.

### Security and isolation

- Engine status: the dedicated Chrome is a work engine for agent-only tasks and the terminal browser, with
  its exceptions stated. Sites can recognize it as automated: `navigator.webdriver` is `true`, and headless
  Chrome reports `HeadlessChrome` in its user agent. `session open` lists these signals in
  `browser.detectable` and in its text output; the MCP instructions and the `session.open` description say
  the same. Nothing hides them. Work that must not look automated belongs to an engine of the user's own
  browser.
- What the engine leaves out: no `Runtime.enable` (page console capture is off until `console capture on`,
  per tab, and is reset when the browser relaunches), no `--enable-automation`, no `userGesture`. Element
  handles, ref resolution, actionability checks, page summaries, waits, and `eval` run in an isolated world
  (`Page.createIsolatedWorld`); `eval --main-world` and `wait --fn … --main-world` run in the page's world
  only on request, and `page.eval` answers with the `world` it used.
- `connect` leaves the download settings of the user's browser unchanged, so a connected session does not
  track downloads (`download list` and `wait --download` fail with `action_failed`).

- Password fields are marked protected (fail-closed if DOM inspection fails): snapshots redact their
  values and masked child text, `get value`, `get attr … value`, and `get html` reject or strip password
  values (`policy_blocked`, exit code 6), and filled inputs are not written to daemon or browser logs.
  `eval` remains an unrestricted page-script escape hatch and CLI `fill` accepts values on argv until
  Phase 2 adds `PolicyEngine` navigation/script gates and `fill --secret-stdin` / `--secret-env` with
  `Redacted<T>`. Planned (Phase 2): sandboxed download and upload paths, and masked cookie values and
  `Authorization` headers.
- CAPTCHA and authentication gates are detected and the agent is paused (exit code 7). No feature solves them.

## 4. Terminal UI and human takeover (Phase 3 and Phase 4)

`browserctl tui` is a daemon client over the Unix domain socket, not part of the daemon ([ADR 0006](adr/0006-loom-inspired-async-declarative-tui.md)). Several TUIs may watch one session concurrently. No third-party TUI library or `@MainActor` code is used. Instead, the generic declarative framework (`TerminalUI`) and POSIX/PTY driver (`TerminalDriver`) live in the sibling `TerminalUI` Swift package, while `ABTUI` holds the browser domain views on top of `TerminalUI`.

```
Input Reader (TerminalDriver) raw termios, SIGWINCH, SGR mouse (never blocks on layout or RPC)
        │
        ▼
SceneHostActor (TerminalUI)   GraphStore, Observation @Bindable stores, events --watch tasks
        │                     drops equal writes; coalesces bursts; zero timers at rest
        │  O(1) CoW snapshot handoff
        ▼
RenderPipelineActor + TaskGroup  selective body eval -> withTaskGroup TextShaper (4,096-entry LRU)
        │                        -> Layout / LIS List anchor -> CellBuffer -> ANSIDiffEncoder (+ Kitty chunks)
        │  atomic frame (one commit per pass; skips superseded generations)
        ▼
Output Writer (TerminalDriver) CSI ? 2026 h ... ANSI runs ... CSI ? 2026 l
```

### Declarative views, observation stores, and async actions

Screens in `ABTUI` are written as pure SwiftUI-style `View` structs built with `@ViewBuilder` from `TerminalUI`, using `@State`, `@Binding`, `@Bindable` with `ObservableStore`, `@Environment`, `@FocusState`, `.task(id:)`, and `.onKeyPress` / `.onMouseEvent` instead of a custom DSL.

- **Graph invalidation and observation.** `GraphStore` tracks dirty view nodes via `Synchronization.Mutex` slots and `Observation.ObservationRegistrar` tracks fine-grained mutations on `ObservableStore` models, re-evaluating only affected subtrees while `ObservableStore` never performs I/O.
- **Live event sources.** Views bind to `events.subscribe` streams via `.task` with zero background polling timers at rest.
- **Async actions without blocking input.** Network/RPC actions run inside `.task` or action closures driven by `TUICommand` through `ABClient`; teardown cancels pending work cleanly.

### Off-thread layout, text shaping, and list stability

- **Incremental layout.** `TerminalUI` proposes integer `(col, row)` sizes across `VStack`, `HStack`, `ZStack`, `Grid`, `ViewThatFits`, `Layout`, `.padding()`, `.frame()`, and `PreferenceKey` geometry propagation.
- **Grapheme-aware text shaping.** Display widths of Korean Hangul syllables, CJK wide glyphs, and ZWJ emoji live in `TerminalUI`'s `TextShaper` cluster cache, shaping rows concurrently inside `withTaskGroup`.
- **Lazy lists and LIS viewport anchoring.** `List` realizes visible rows with keyed diffs and LIS anchoring inside `ScrollView(anchor: .bottom)` so streaming logs and semantic `@eN` trees keep reading stability without jumping.
- **Latest-wins frame commits.** `TerminalDriver`'s `LiveTerminalDriver` acknowledges `DECSET 2026` synchronized frames back to `RenderPipelineActor`, coalescing intermediate state mutations into one commit.

```
┌ ● default   [t1 Sign in] [t2 Docs]                    headless · AGENT ┐
│ ← → ⟳  https://example.test/login                                      │
├───────────────────────────────────────────┬────────────────────────────┤
│ Page (semantic)                           │ Action log                 │
│   heading "Sign in"                       │ 12:01:03 agent open …      │
│ ▸ [e1] textbox "Email"                    │ 12:01:04 agent fill @e1    │
│   [e2] textbox "Password" ••••            │ 12:01:05 ⚠ human_required  │
│   [e4] button "Continue"                  ├────────────────────────────┤
│                                           │ Console · Network          │
├───────────────────────────────────────────┴────────────────────────────┤
│ : command line · status · key hints                                    │
└────────────────────────────────────────────────────────────────────────┘
```

### Standalone browsing, reader, search and hints

`browserctl tui [url]` is also a terminal web browser of its own. `TUICommand+Bootstrap` validates
`--mode` (`semantic`, `reader`, `pixel`) and `--graphics` (`auto` via `TerminalCapabilities.detectGraphics`,
`kitty`, `half-block`) before the screen is taken, then either attaches to a running session in watch mode
(no URL; `--takeover`/`--headed` take the lease) or, with a URL or when no daemon or session exists, starts
both with `autoStart`, honors `--headed` and the `FROLOTH_BROWSER_*` policy, runs `page.open` and
`control.takeover`, and hands the lease back on quit.

- **Reader view.** `TUIRequests.snapshot(session:mode:)` reads a `full` snapshot for the reader and an
  `interactive` one otherwise, both with the 50,000-token budget so an agent's `--diff` baseline is never
  replaced. The pure `ReaderDocument` turns any snapshot (or its Markdown) into headings, paragraphs with
  inline `Title [eN]` links, nested `•` lists, `│` table rows, `▌ [Alert]` callouts, `[image: alt]` and
  form controls, wrapped to `min(max(24, width - 4), 76)` columns. Protected fields show only `••••`.
  Every `@eN` takes focus with `▸` and activates exactly as in the semantic tree.
- **Find and hints.** `/` (or `:find`) matches rows or reader blocks case-insensitively; `n`/`N` wrap.
  `f` gives every focusable element a fixed-length, prefix-free home-row code (`a`…`l`, then `aa`…), and a
  unique prefix focuses and activates it. Matches are marked `•` and underlined, hints `[a]`, never by
  color alone.
- **Layout.** `l` or `:logs` toggles the log column; it is also dropped below 64 columns.

### Pixel view: half blocks, insert mode and the pointer

- `BrowserTUIState.graphics` defaults to Kitty. With `.halfBlock`, `PixelFrame.rgba` is decoded lazily by
  `PNGDecoder.decodeRGBA` and drawn by `HalfBlockImage` (`▀`, foreground the top pixel, background the
  bottom one), and frames are requested at 2×4 pixels per cell instead of 10×20. `:graphics` switches
  protocols and restarts the screencast.
- `i` (lease required) enters `PIXEL INSERT`: every key becomes `control.humanInput` `press` (named keys,
  modifiers, single-scalar characters) or `insertText` (multi-scalar characters) at once. `promptText`
  stays empty, so typed text is never stored, drawn or logged; `Esc` or `Ctrl+]` leaves.
- `handlePixelMouse` keeps the left-button press point: a press clicks, a release elsewhere after a move
  drags (`mouseDrag`); right and middle presses click with that button; the wheel scrolls.

### Control lease (pure state machine in `ABCore`)

```
AgentControl ──request(reason)──▶ HandoffRequested ──accept──▶ HumanControl(owner) ──release──▶ AgentControl
```

- A handoff is requested by the agent (`request-human`), by gate detection in the daemon, or by a person.
- During `HumanControl`, mutating commands from other clients wait until their timeout and then fail with
  exit code 7. An agent waits with `wait --for human-done`.
- On release the ref table is cleared. The `control.released` event says only whether the URL changed.
- Human input is logged as `human typed 12 chars into @e2 [redacted]`, never as content.

| Level | Method | State kept | Use | Phase |
| --- | --- | --- | --- | --- |
| 1 | Semantic control in the terminal: move focus across refs, type, click, masked input | Everything (same browser) | Login, 2FA codes; works over SSH | 3 |
| 2 | Pixel view in the terminal (`Page.startScreencast`, Kitty graphics or truecolor half blocks) with mouse and keyboard forwarding | Everything | Image CAPTCHAs | 4 |
| 3 | Relaunch headed (`takeover --headed`) | Cookies and tabs only | Passkeys, sites that reject headless | 2 and 3 |

Takeover must also work without the TUI: `takeover`, `handback` and exit code 7 give CLI and MCP agents
the same flow.

## 5. Package and concurrency

```
browserctl (exe) ──▶ AutomatedChromeCLI ──▶ ABClient ──▶ ABProtocol ──▶ ABCore
        │                 ├──▶ ArgumentParser, ABSystem, ABTransport, ABChromium (install), TerminalDriver
        │                 └──▶ ABTUI (──▶ TerminalUI), ABMCP (schema only) ──▶ ABProtocol, ABCore
        └──▶ HubDaemon ──▶ BrowserKit (daemon, FIFO queue, command-line routing; no NIO)
                └──▶ ABDaemon ──▶ ABChromium ──▶ ABCDP ──▶ ABTransport ──▶ NIO
                                └──▶ ABProtocol, ABSystem, ABTransport
```

| Target | Kind | Content |
| --- | --- | --- |
| `ABCore` | Pure | `JSONValue`, `DelimitedFramer`, `ABError`, `ErrorCode`, `ExitCode`, `SessionID`, `ProfileName`, `TabID`, `TabInfo`, `AppPaths`, `withDeadline`, `PageURL`, `ActionTarget`, `KeyPress`, `ActionPlanner`, `WaitSpec`, `PageProperty`, `Ref`, `RefTable`, raw accessibility input types, `SnapshotNormalizer`, `SnapshotRenderer`. Later: policy engine, control lease. |
| `ABProtocol` | Pure | JSON-RPC messages and codec, method DTOs, `CLIEnvelope`, protocol version, `CommandCatalog`. |
| `ABSystem` | Boundary | The target that imports the platform libc for the automated Chrome targets: `posix_spawn` with descriptor mapping, child reaping, `flock`, signals, private directories, build identity, and process start times. Raw `termios`, `TIOCGWINSZ`, `SIGWINCH`, and `PtyPair` live in standalone `TerminalDriver`. |
| `ABTransport` | Boundary | Adapts the pure framer to NIO: framed channels over pipes and Unix sockets. |
| `ABCDP` | Pure codec and one actor | CDP codec, `CDPConnection`, `CDPTransport`, `PipeTransport`, `ScriptedTransport`. Hand-written domain types are added as they are needed. |
| `ABChromium` | Boundary | Browser lookup, launch arguments, `ChromiumLauncher`, `ChromiumBrowser`, `BrowserTabs`, `BrowserPage`, `SnapshotCollector`, `ActionExecutor`. |
| `ABDaemon` | Boundary | `SessionManager` (profiles, idle sessions), `SessionCommandQueue` (per-session FIFO serialization), janitor, request router, daemon run loop, idle exit. |
| `ABClient` | Boundary | Daemon auto-start, handshake, request and response. |
| `ABFixtureServer` | Test support | Local HTTP server (`NIOHTTP1`) and fixture pages. |
| `ab-fake-browser` | Test support | An executable that answers on the DevTools pipe like a browser (`Browser.getVersion`, `Browser.close`, an empty result for anything else). Daemon and session tests run with it where no browser can start. |
| `ABTUI` | Pure views | Browser TUI views, `@Bindable` stores, and semantic/pixel takeover helpers built on standalone `TerminalUI`. Imports only `Foundation`, `Observation`, `Synchronization`, `ABCore`, `ABProtocol`, and `TerminalUI`. |
| `ABMCP` | Boundary (Phase 3) | Stdio MCP server generated from `CommandCatalog`, driving the `browserctl` daemon through `ABClient`. |

`ABTransport` was added during M1.0: three targets need the same NIO framing code.

### Rules

- `ABCore` and `ABProtocol` contain only `Sendable` value types and import nothing but Foundation (for
  `Codable`, `Data`) and each other. `ABTUI` is verified by `PurityTests`, importing only
  `Foundation`, `Observation`, `Synchronization`, `ABCore`, `ABProtocol`, and `TerminalUI` while keeping raw
  `termios`, `TIOCGWINSZ`, `SIGWINCH`, and PTY I/O in `TerminalDriver`.
- Within the automated Chrome targets, only `ABSystem` may import `Darwin`, `Glibc` or `Musl`.
- State that lives across suspension points is owned by an actor: `CDPConnection`, `SessionManager`,
  `BrowserTabs`, `BrowserPage`, and in standalone `TerminalUI`, `SceneHostActor` and `RenderPipelineActor`. Neither
  the daemon, `ABTUI`, nor `TerminalUI` uses `@MainActor` code; `TerminalUI` coalesces frames by latest generation
  and runs zero timers when idle.
- All socket and pipe I/O runs on NIO event loops and reaches structured concurrency through
  `NIOAsyncChannel`. Channel handlers only adapt framing. `EventLoopFuture` does not appear in any public API.
- Time is read through an injected `Clock` where a test needs to control it.
- A cancelled or timed-out caller must not leave a continuation pending: `CDPConnection.send`,
  `BrowserPage.waitNextEvent`, and `ChildProcess.waitForExit` resume cleanly on cancellation.
- A per-session `SessionCommandQueue` with one consumer task serializes page commands so actor re-entrancy
  cannot interleave two actions (implemented). Planned: bounded event fan-out with drop counters (the
  counter exists in `CDPConnection`).

### Package settings

Since BH-7.3 the targets are built by the BrowserHub root `Package.swift` from `froloth-browser/Sources`.
Swift tools 6.2, language mode 6, macOS 26. Every engine target and `HubDaemon`, including tests, uses
`treatAllWarnings(as: .error)`, `ExistentialAny`, `InternalImportsByDefault` and `MemberImportVisibility`.

Dependencies: `swift-nio` 2.105.3 or later (`NIOCore`, `NIOPosix`, `NIOHTTP1` for the fixture server) and
`swift-argument-parser` 1.8.2 or later (only in the `AutomatedChromeCLI` target). Not used: swift-nio-extras,
swift-nio-ssl, swift-log, Network.framework, `URLSession`, any TUI library.

### Build and test

```bash
eyebuild xcode-check FrolothBrowser.xcworkspace
eyebuild xcodebuild dev-ws -- -workspace FrolothBrowser.xcworkspace -scheme FrolothBrowser -destination 'platform=macOS' test
eyebuild swift dev -- build
eyebuild swift dev -- test
eyebuild swift dev -- test --filter 'ABCoreTests|ABProtocolTests|ABCDPTests'   # no browser needed
eyebuild swift dev -- build --show-bin-path
eyebuild rm dev
```

Tests that need a browser are skipped, and reported as skipped, when none is installed. They fail when a
browser is installed but cannot start, for example on a Mac with no logged-in desktop session. Temporary
profiles and homes follow `TMPDIR`.

## 6. Milestones and verification

### Phase 1 — an agent logs in to a fixture app, headless

| Milestone | Content | State |
| --- | --- | --- |
| M1.0 Walking skeleton | Package, CLI → daemon → Chrome over the pipe, `session open/list/close`, `daemon status/stop`, measurements | Done |
| M1.1 Pure core | Refs, normalizer, renderers, `CommandCatalog` | Done |
| M1.2 Daemon | Named profiles, session idle timeout, janitor. Moved out: the per-session command queue goes to M1.3, where the first command that needs it appears; the peer uid check stays an open item. | Done |
| M1.3 Commands | Snapshot collector, per-session command queue, `open` `snapshot` `click` `fill` `type` `press` `wait` `eval` `screenshot` `get` `back` `forward` `reload` | Done |
| M1.4 Fixture E2E | Login flow, secret protection, named-profile cookies, error contracts, concurrent queue serialization, and real-Chrome janitor recovery against `ABFixtureServer` | Done |

Phase 1 is complete when unit, integration and end-to-end tests pass 20 times in a row, there are no
warnings, the login fixture snapshot matches its golden file byte for byte, and no browser survives a
killed daemon once the janitor has run.

### Phase 2 — real-web completeness

| Milestone | Content | State |
| --- | --- | --- |
| M2.0 Multi-tab and popups | `TabID`, `TabInfo`, `BrowserTabs`, per-tab `BrowserPage` event isolation, `--tab`, `openedTab`, `tab list/new/switch/close` | Done |
| M2.1 Selector grammar and snapshot budgets | `text=…`, `role=…`, `--mode text`, `--diff`, `--viewport`, `--scope`, `--depth`, `--max-tokens` | Done |
| M2.2 Dialogs, secret input, and policy engine | JS dialogs, `fill --secret-stdin` / `--secret-env` with `Redacted<T>`, `PolicyEngine` allow/deny rules | Done |
| M2.3 Cookies, storage, downloads, uploads, and PDF | `Storage.*` cookies and storage, sandboxed downloads and uploads, PDF export | Done |
| M2.4 Network, console, emulation, and event streaming | Network and console inspection, interception, viewport emulation, sequenced NDJSON `events --watch` deltas for `ABTUI` `Source` slots | Done |
| M2.5 Session journal, resume, and headed relaunch | `state.json`, `session resume`, headed relaunch carrying cookies and tabs | Done |
| M2.6 Managed browser install and Linux CI | `froloth-browser install` (pinned Chrome for Testing), Linux CI (`ProcessTable`, unit and browser suites) | Done |

Additional Phase 2 targets (covered in M2.1–M2.6): cross-site frame scoping (`snapshot --scope`),
readable `--mode text` extraction, and Linux verification.

Linux: CI builds and runs the browser-free test layers at the start of Phase 2, and runs the browser
layers on a pinned Chrome for Testing by its end. Both platforms must share the same golden snapshots.
Linux cannot be verified on the development machine (no Swift SDK and no container runtime installed), so
the Linux branch of `ABSystem` is unverified until that CI exists.

### Phase 3 — TUI, takeover, MCP

| Milestone | Content | State |
| --- | --- | --- |
| M3.0 Declarative `ABTUI` core and layout | `TUIView`, `@TUIBuilder`, `SlotStore` (`SlotMask`), `VStack`/`HStack`/`ZStack`/`Grid`/`ViewThatFits`, relayout boundaries, grapheme width table and 4,096-entry LRU `TextShaper`, `CellBuffer`, `ANSIDiffEncoder` (`DECSET 2026`), `TUITestDriver`, and `PurityTests` gate | Done |
| M3.1 Off-thread render pipeline, `List` stability, and raw terminal | `TUISessionActor`, `TUIRenderActor` (`withTaskGroup` shaping, latest-wins backpressure, zero idle timers), `ScrollView(anchor: .bottom)`, keyed `List` (`lazyMargin`, `lazyKeep`, LIS anchor), `exclusive` async actions, `ABSystem` raw `termios`/`TIOCGWINSZ`/`SIGWINCH`, seeded `ListStabilityTests`, and a `pty` smoke test | Done |
| M3.2 Control lease, gate detection, and CLI takeover | `ControlLease` in `ABCore`, auth and CAPTCHA gate detection, `takeover`, `handback`, `wait --for human-done`, exit code 7, and redacted human input logging | Done |
| M3.3 Interactive `froloth-browser tui` screens and Level 1 takeover | Session and tab bar, URL bar, semantic `@eN` tree with focus and `SecureField` masked input, bottom-pinned action, console, and network panes over `events.subscribe`, command bar, and `PtyPair` plus Chrome takeover tests | Done |
| M3.4 `ABMCP` stdio bridge and external `connect` | One-to-one MCP tools generated from `CommandCatalog` (including `takeover` and `handback`), plus WebSocket `connect` to an externally started browser | Done |

### Phase 4 — completeness and hardening

| Milestone | Content | State |
| --- | --- | --- |
| M4.0 Off-thread pixel view (Level 2 takeover) | `Page.startScreencast` frame retention, PNG dimension parse, `KittyImage` rendering, and `.onMouseEvent` `mouseClick`/`mouseScroll` forwarding | Done |
| M4.1 HAR, trace export, and action recording and replay | HAR 1.2 export, `Tracing.start/end` export, and redacted `record`/`replay` keeping password and secret values out of recordings | Done |
| M4.2 Performance budgets, TUI frame profiler, and fuzzing | `scripts/measure-cli-latency.sh` CLI latency gates, `TestRenderer` frame-budget tests (zero idle wakeups, bounded dirty cells), and deterministic seeded fuzzing | Done |
| M4.3 Schema freeze, distribution, and engine protocol evaluation | Canonical JSON + MCP v1 schema (`Tests/Fixtures/schema-v1.json`), `scripts/package-release.sh`, [ADR 0007](adr/0007-second-engine-evaluation.md), and [ADR 0008](adr/0008-distribution-and-binary-name.md) | Done |
| M4.4 Standalone terminal browser | `tui [url]` bootstrap (daemon, session, `page.open`, lease), reader view (`ReaderDocument`), `/` find, `f` link hints, `l` log toggle, `HalfBlockImage` truecolor fallback, `i` pixel insert mode, right/middle click and drag forwarding; CLI `hover`/`select`/`drag`/`scroll` and resilient `@eN` replay | Done |

### Verification layers

| Layer | Subject | Method | State |
| --- | --- | --- | --- |
| 1. Pure units | Framer, codecs, error and exit codes, paths, refs, normalizer, renderers, command catalog, target/key/URL parsers, selector grammar and matcher, budgeter, Markdown, differ, ref commit rule, action planner | Parameterized `swift-testing`; the framer is cut at every byte boundary; normalized login snapshots match recorded Chrome 159 goldens byte for byte | Implemented |
| 2. Scripted CDP | `CDPConnection`; the request router without a browser | `ScriptedTransport`, no browser | Implemented |
| 3. Real Chrome | Launch, multi-frame/shadow-root/OOPIF snapshot collection, action execution, navigation/history/wait, multi-tab and popup isolation, `text=`/`role=` across shadow roots and frames, viewport, budgets, text mode and diffs | `ABFixtureServer` and headless Chrome | Implemented |
| 4. CLI black box | Built binaries, daemon lifecycle, output contract, profiles, idle sessions, janitor, all 13 page commands, `tab list/new/switch/close`, `--tab`, concurrent FIFO queue, login E2E | Private `FROLOTH_BROWSER_HOME`; JSON envelope and exit codes; missing browser; idle exit; daemon killed with `SIGKILL` against both `ab-fake-browser` and real Chrome | Implemented |
| 5. TUI | Declarative views, layout, list stability, off-thread frame coalescing, and raw terminal | Headless `TestRenderer` (7-state matrix at `120x40` and `80x24`, frame-budget assertions, reader/search/hints, half-block frames from real PNG bytes, pixel insert and pointer forwarding) and `PtyPair` (`TerminalDriver`) + real Chrome takeover and standalone-browser E2E | Implemented |

The fixture server listens on `127.0.0.1` with a system-chosen port. The same server answers for
`localhost`, which Chrome treats as another site, so one server produces cross-site frames. Fixture pages
are static and use no timers. Planned: server-side gates that a test opens and closes, instead of sleeps.

## Measurements

Chrome 159.0.8154.58, Swift 6.4.2, macOS 27.2, Apple silicon. Latencies are wall-clock times of the whole
CLI process, release build.

| What | Result |
| --- | --- |
| Clean release build (dependencies fetched from the local cache) | 27 s |
| Process spawn baseline (`/usr/bin/true`), n=50 | p50 2.1 ms |
| `froloth-browser --help`, n=50 | p50 7.2 ms |
| `daemon status` with no daemon (NIO start and failed connect), n=50 | p50 9.9 ms |
| `session list` with a running daemon (connect, hello, one call), n=50 | p50 10.7 ms, max 23.7 ms |
| `session open`, existing session, n=50 | p50 10.7 ms |
| `session open`, daemon not running (daemon start and browser launch), n=5 | p50 365 ms, max 863 ms |
| `session open`, daemon running (browser launch), n=5 | p50 342 ms |
| `open` (warm daemon/browser, static fixture page), n=10 | p50 18.1 ms, max 20.1 ms |
| `snapshot` (interactive, static login form), n=10 | p50 13.4 ms, max 14.4 ms |
| `fill @e1 ...` (email field, static login form), n=10 | p50 117.5 ms, max 142.9 ms |
| `click @e3` (button click without navigation, static login form), n=10 | p50 148.6 ms, max 165.5 ms |
| `session close` after 3 s idle, n=5 | p50 125 ms |
| Browser process group, headless `about:blank`, idle | 11 processes, 818 MiB RSS sum (shared pages counted more than once) |
| Daemon with one session | 10.3 MiB RSS |
| Browser exit after its parent dies, browser up 3 s, n=3 | 0.11 s, 0.14 s, 0.73 s |
| Browser exit after its parent dies right after startup, n=5 | 2.9 s, 4.2 s, 9.1 s, 9.2 s, and one still alive at 29 s (gone within about 40 s) |
| `Browser.close` to exit, browser up 1 s | 1.1 s |
| `Browser.close` right after startup | Can exceed the 5 s grace period; the process group is then killed |

Not measured: Linux build and behaviour, memory with real pages, behaviour of Chromium, Edge and
`chrome-headless-shell`.

Verification state of M1.0: the full suite (56 tests at the time) passed six times in a row. The desktop
login session of the development machine then ended, and from that point every Chrome launch aborted. The
changes made afterwards (browser cleanup when attaching to the pipe fails, the exit-status wait and abort
hint in the launcher, daemon fail-fast, the idle setting, three daemon lifecycle tests) are covered by the
54 tests that need no browser, which pass. The five tests that launch a browser must be run again in a
logged-in session.

Verification state of M1.1: built and tested while the same machine still had no desktop session. Of 92
tests, the 87 that need no browser pass; the same five browser tests fail at launch. The snapshot tests
use hand-written trees, not trees recorded from Chrome, because no browser could start. The assumptions
this leaves are listed under Open items.

Verification state of M1.2: same machine, still no desktop session. Of 102 tests, 97 pass and five fail.
The five are the two Chrome integration tests and the real-browser case of the three session lifecycle
tests; the `ab-fake-browser` case of those three passes. Profiles, idle sessions and the janitor are
tested only with the stand-in and with `/bin/sleep` as a leftover process, never with Chrome. The daemon
and end-to-end tests passed ten times in a row. Linux code in `ProcessTable` (reading `/proc`) is not
compiled or run.

Verification state of M1.3 and M1.4 (Phase 1 complete): tested in an active macOS desktop session against
Chrome 159. All 121 tests across 6 targets (`ABCoreTests` 58, `ABProtocolTests` 11, `ABCDPTests` 9,
`ABChromiumTests` 15, `ABDaemonTests` 10, `ABEndToEndTests` 18) build with zero compiler warnings and pass
20 times in a row (3m43s pre-review; 4m1s after independent review fixes). Recorded Chrome 159 login snapshots
match `Tests/Fixtures/login.interactive.snap` and `login.full.snap` byte for byte, wrong-password/protected-field
redaction and `policy_blocked` checks pass, and real-Chrome `SIGKILL` janitor recovery on a named profile
succeeds without touching `SingletonLock`. Linux code remains uncompiled and unverified until Phase 2 CI.

Measured Chrome 159 target behavior (M2.0): `Target.setDiscoverTargets({discover: true})` emits
`Target.targetCreated` for initial `page` targets alongside `browser_ui` and `service_worker` targets, so
`BrowserTabs` filters strictly on `type == "page"`. Trusted `<a target="_blank">` clicks emit
`Target.targetCreated` with `openerId` and an initially empty URL followed by `Target.targetInfoChanged` with
the committed URL and title. Calling `Target.closeTarget` on the sole remaining page target leaves headless
Chrome running with zero page targets, so `tab close` rejects closing the last tab with `action_failed` (exit
code 1).

Verification state of M2.0 (Multi-tab and popups): tested in an active macOS desktop session against Chrome
159. All 127 tests across 6 targets (`ABCoreTests` 62, `ABProtocolTests` 11, `ABCDPTests` 9,
`ABChromiumTests` 16, `ABDaemonTests` 10, `ABEndToEndTests` 19) build with zero compiler warnings and pass
10 times in a row. Popup auto-discovery (`openedTab`), per-tab ref/event isolation, `--tab` targeting, per-tab
default screenshot filenames (`screenshot-t1-1.png` / `screenshot-t2-1.png`), opener active-tab promotion on
close, and last-tab close guard are verified against real Chrome.

Verification state of M2.1 (Selector grammar and snapshot budgets): tested in an active macOS desktop
session against Chrome 159. All 165 tests across 6 targets (`ABCoreTests` 86, `ABProtocolTests` 15,
`ABCDPTests` 9, `ABChromiumTests` 20, `ABDaemonTests` 10, `ABEndToEndTests` 25) build with zero compiler
warnings and pass 10 times in a row. `swiftlint lint --strict` reports no violation.
The login golden snapshots and
the raw Chrome fixture are unchanged and still match byte for byte. The `/selectors-and-budgets.html`
fixture covers `text=` and `role=` actions and queries in the main document, a closed shadow root, a
same-site frame and a cross-site frame; `--viewport` before and after scrolling and with `overflow: hidden`, with a `--viewport --diff` baseline
kept apart from the whole-page `--diff` baseline;
`--depth 1` hints, `stale_ref` for a cut node and `--scope @f1` reaching it; `--max-tokens` byte budgets;
`--mode text` without the password value; and `--diff` baseline, `diff=unchanged`, `+`/`-` after DOM
changes and usage errors for `--diff --mode text` and `--diff --scope`.

## Open items

- Running on macOS without a desktop session (SSH-only hosts, CI): Chrome 159 cannot start there. Evaluate
  `chrome-headless-shell` when `browserctl install` is built; this may change ADR 0005.
- Lifeline: a supervisor process per browser that kills it when the daemon dies. Decision for now:
  janitor only. The janitor runs before a new daemon opens any session, so a profile is never used by two
  browsers, and a leftover Chrome exited by itself within about 40 seconds in every measurement. Review if
  a browser is seen to survive its daemon for longer. The owner was told and has not objected.
- Peer uid check on the daemon socket. The socket directory is `0700` and the socket `0600`, so only the
  same user and root can connect today.
- The ref table grows with every new node delivered within one generation. A page that never navigates
  and keeps adding nodes needs a limit.
- Binary name: a public CLI with the same name and a similar command grammar exists on npm. Review before
  distribution.
