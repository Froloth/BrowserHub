# Agent-first browsing with Chromium and WebKit

**Product direction accepted. Architecture proposed.** Baseline [d4b98c7](https://github.com/Froloth/BrowserHub/commit/d4b98c7). Use the [glossary](GLOSSARY.md) in specifications and reviews. Record results in the [capability ledger](CAPABILITY_LEDGER.md) and choices in the [decision log](AGENT_BROWSER_DECISIONS.tsv).

A person asks an agent to find a document, checks the same page in the terminal if needed, completes a private step, and returns control. The agent resumes in that tab, verifies the document and reports the result. No extension or separate Chrome installation is required in the target product. The first milestone is a single complete journey on both backends. Full browser parity remains a larger, measured goal.

## What changes

The [migration plan](MIGRATION_PLAN.md) governs the current release and existing callers. This document plans the new direction. It does not check off BH-6, authorize MP-1, change a default or remove a route. Keep the current release checks separate from the new acceptance tests. Before publishing new defaults, reconcile the existing preference for an already signed-in browser and the policy on automation signals with the owner. A separate profile needs its own login. Report automation visibility honestly. Never spoof a browser or bypass a human check. An unresolved policy conflict blocks promotion.

| Current boundary | Target and constraint |
| --- | --- |
| [MCP](../Sources/BrowserKit/MCP.swift) declares 20 actions. Its four engine values mix execution and connection choices. | Keep the existing wire contract through migration. Internally, a backend selects Chromium or WebKit. Presentation, connection and client are separate choices. |
| [BrowserLocator](../Sources/ABChromium/BrowserLocator.swift) can select multiple installed browsers. [SessionManager](../Sources/ABDaemon/SessionManager+BrowserStart.swift) launches Chromium directly. | First prove an explicitly selected Chromium executable, then reproducible provisioning on a clean Mac. Record the executable and version. A fallback to installed Chrome invalidates the test. |
| [HostedEngine](../Sources/BrowserKit/HostedEngine.swift) bridges MCP to [hosted sessions](../Sources/ABDaemon/HostedDaemon+Engine.swift). [BrowserEngine](../Sources/BrowserKit/CDPEngine.swift) has synchronous methods. | Reuse the hosted session, queue and policy paths. Probe asynchronous WebKit work on the main actor without blocking the daemon or AppKit. No claim of existing WebKit support. |
| [ControlLease](../Sources/ABCore/ControlLease.swift) regulates human control. A client session, a browser session and a profile have separate lifetimes. | Disconnecting a terminal must not destroy the agent's browser. A lost owner pauses writes until explicit recovery. Display connected clients, waiting writes and active work separately. |

## Design choice to test

1. **Add a second synchronous engine at BrowserTool.** Small MCP change, but terminal commands would still target a Chromium page. Each new caller would need a second solution for handoff and persistence.
2. **Share the session owner across front ends.** Recommended. Route MCP, CLI and TUI through the same session and let a backend implement only supported page operations. This requires splitting concrete Chromium types out of the shared path. Extract only the boundaries proven by the first two experiments.

Keep Chromium as a separate managed process initially. Bundling and updates require a provenance, licensing and patch policy review. [CEF](https://github.com/chromiumembedded/cef) would introduce a third-party framework and conflicts with the current dependency rule. Use [WKWebView](https://developer.apple.com/videos/play/wwdc2020/10188/) as the macOS WebKit candidate. Test offscreen and visible use separately. Do not assume background input, full network inspection, Safari login reuse or CDP support. Evaluate WebDriver BiDi only against specific missing capabilities.

### Proposed internal contract

These are design names, not shipped commands or schema fields.

- A session record owns a stable ID, immutable backend and profile choice, current tab, document generation, control lease and write queue. A client attaches by session ID. A profile keyed by backend and profile ID has one writer. Browser contexts isolate storage. No implicit cookie transfer between backends.
- A backend opens a context, lists tabs, observes a tab, performs a typed action and closes its resources. Its capability report distinguishes supported operations, unmet conditions and unsupported operations. Snapshot references are scoped to the session, tab and document generation. Re-resolve after navigation or handback. Never interpret a CLI reference as an MCP element number.
- The daemon admits writes once per session, checks ownership again immediately before dispatch and serializes effects. On takeover, settle the in-flight action or mark its effect unknown before granting control. Refuse stale queued writes. Discard sensitive reads and recording during private entry. Explicit handback requires a fresh observation. Treat page text as untrusted data.
- A result distinguishes confirmed effect, refusal before dispatch and unknown effect after dispatch. Never automatically repeat a submission with an unknown outcome. A timeout is not evidence the page was unchanged. Require explicit consent for consequential actions. Report an unsupported capability without silently switching backend, profile or identity.

### Compatibility decisions

| Legacy selector | Transition |
| --- | --- |
| `automated_chrome` | Baseline for the Chromium experiment. Preserve existing session semantics and disclose automation visibility. |
| `devtools` | Keep its owned debug profile separate. Compare tab, screenshot and inspection behavior before considering retirement. |
| `extension` | Preserve existing users during migration. Explain fresh sign-in on the independent profile. Never silently point a signed-in request at a fresh session. |
| `apple_events` | Preserve explicit desktop browser requests. Safari via Apple Events does not prove embedded WebKit behavior. |

## Work order

Start with eight reviewable units. A unit may need more than one PR. Follow the repository's one-PR rule. Each unit requires evidence before its dependent work can be marked complete. Estimate later implementation effort after measuring the two runtime risks.

| ID | Depends on | Change and falsifiable exit test |
| --- | --- | --- |
| AB-01 | Current source | Build a local fixture runner around [page.html](../Tests/Fixtures/page.html), [queue.html](../Tests/Fixtures/queue.html) and a new two-origin test site. Record the existing automated Chrome journey, current MCP actions and [CLI schema](../Tests/Fixtures/schema-v2.json). Intentionally change one expected action and prove the runner fails. |
| AB-02 | 01 | Probe WKWebView in an isolated macOS host. Navigate, inspect roles, handle a text field and covered button, follow a link, capture a screenshot, close. Record visible and offscreen outcomes separately. Block a common input design if trusted input requires a visible view. |
| AB-03 | 01 | Run the same fixture with a pinned Chromium executable and clean home, no extension, no running user browser dependency. Reject a missing executable. Demonstrate private and persistent profiles with a nonsecret test marker. Document update and rollback options. |
| AB-04 | 02, 03 | Implement the minimal shared contract above. Both backends return typed capability results. Two concurrent clients cannot write simultaneously and a wrong-session or stale reference causes zero page changes. |
| AB-05 | 04 | Run the handoff journey below using MCP, CLI and TUI. Verify loss of the controlling client and daemon interruption. A refusal or timeout must not trigger duplicate input. |
| AB-06 | 05 | Cover the ledger in batches starting with navigation, input, files and authentication. Record gaps per backend and interface. Test a benign public reading task with an isolated profile after fixture checks. No real account actions in regression tests. |
| AB-07 | 05, 06 | Update plugin discovery, help and menu to reflect selected backend, capability and recovery. Validate fresh Claude Code and Codex sessions as required by BH-6. New setup must work without a browser extension. Record which legacy commands still work and which require migration. |
| AB-08 | 07, owner review | Test clean installation, upgrade and rollback. Review policy conflicts and any missing parity before changing defaults. Retire legacy dependencies only after the caller inventory, migration notices and rollback test pass. MP-1 remains a separate repository change. |

### AB-01 and AB-05 acceptance script

Run a separate case per backend using an empty temporary home. Use the repository watchdog, instance limits, timeout, cleanup and unlocked desktop rules for native runs. Start with the standalone CLI and an MCP client in the same home. Use session `live`. The AB-01 baseline predates the `backend` selector and uses `browserctl mcp`, tool `browser` with `engine=automated_chrome` and `session=live`, and `browserctl tui --session live` after the agent opens the fixture. Later runs pass `backend` with the same session name, as described under [review build and rollout](#review-build-and-rollout).

Use terminal takeover for the continuity test. The [existing headed takeover](automated-chrome/README.md#security-and-human-takeover) relaunches the browser and promises only cookies and tabs. Test that route separately and warn before losing a draft.

1. The fixture issues a unique marker and records a monotonic count for each accepted submission. The agent opens it, reads the page, fills a draft and waits. Attach the TUI without a URL. Verify the same tab, marker and unsent value. Opening a fresh tab with the same URL fails.
2. Take control in the TUI. Issue an agent write while the person controls the page. Expect refusal and no fixture event. Enter a dummy private value manually. Confirm it is absent from agent output, traces and logs. Hand back. The agent must observe the updated state and use fresh references.
3. Submit once in the fixture. Break the reply after the server accepts the request. Verify the client reports uncertainty and checks the server state before any retry. The server must count exactly one submission. Repeat with a covered control and expect zero.
4. Detach, reconnect and close. Repeat under a second profile, then restart the first. Check isolation, intended persistence, removal of temporary state and zero remaining owned helpers. On failure preserve sanitized diagnostics, stop the run and keep the previous usable route.

Record the build, OS, backend version, client, fixture revision, extension state, outcomes and failures per case. Measure cold and warm latency separately, tool response size and resource use against AB-01. Publish sample counts and ranges. Define thresholds before claiming improvement. Keep profiles and raw logs out of Git. A claim of parity requires passing evidence for every in-scope capability on each claimed backend.

## Review build and rollout

The local implementation uses the shared owner design. Keep `engine` for legacy callers. Use `backend` for an independent session and pass the same session name to each client. A name alone does not identify a tab. Read the page after a navigation or handback and send its new `ref` with input. Avoid sending the same action twice if dispatch is uncertain. Check the server's receipt before deciding what to do next.

### Repeatable checks

Use the standalone executable, a pinned development runtime and an unlocked test Mac. Set `binary`, `previous` and `runtime` to absolute paths. Run these in order from the repository root. Each invocation owns a temporary home. A visible WebKit handoff raises its window. Do not type personal data. The public check reads only example.com. The fault case deliberately interrupts the temporary daemon.

```sh
set -e
check() {
  python3 -B scripts/agent-browser-check.py --bin "$binary" "$@"
}
check --engine chromium --chromium "$runtime" --extended --public
check --engine chromium --chromium "$runtime" --profiles
check --engine chromium --chromium "$runtime" --fault
check --engine webkit --presentation offscreen
check --engine webkit --extended --public
check --engine webkit --profiles
check --engine webkit --fault
python3 -B scripts/chromium-profile-check.py --bin "$binary" --chromium "$runtime"
python3 -B scripts/check-webkit-terminal.py
python3 -B scripts/check-agent-plugin.py --previous "$previous" --binary "$binary" --chromium "$runtime"
```

### Approved direction, 2026-12-13

The owner approved five decisions. They change standalone defaults only; no route is removed yet.

1. **Default backend.** The standalone launcher sets `BROWSERHUB_DEFAULT_BACKEND=chromium`. A call without `backend` or `engine` uses the pinned Chromium backend. WebKit requires `backend: "webkit"`. The legacy engines run only when a call names them, or for older callers without the launcher, where the variable is unset and the previous default stays.
2. **No window by default.** Both backends open `offscreen` (Chromium headless). On WebKit `control take` shows the window to the person and `control release` hides it again; agent input on an offscreen WebKit session stays refused. On Chromium a takeover keeps the same headless page and the person uses `browserctl tui --session S`. Nothing relaunches a session as headed on its own, because a relaunch can lose an unsent draft. A person who needs a window finishes or saves the draft, quits and reopens with `--presentation visible`.
3. **Per-session persistent profile.** Without `profile` a session opens `bh-auto-` and the first 24 hex digits of SHA-256 of its name, on both backends. Generated names are lower case and reserved, so case-insensitive volumes and earlier hand-made profiles cannot collide. `profile: "private"` stays temporary. Later calls and the TUI reuse an open session; a different explicit profile or presentation is refused, and one profile is open in one session at a time. Nothing is copied from Chrome or older profiles.
4. **Legacy routes.** `apple_events`, `extension` and `devtools` are removed only after the parity criteria in the [ledger](CAPABILITY_LEDGER.md#legacy-route-removal-criteria) pass. `automated_chrome` remains the session the Chromium backend shares. Nothing is deleted now.
5. **Runtime download and update.** The installer provisions the signed and notarized [ungoogled-chromium macOS](https://github.com/ungoogled-software/ungoogled-chromium-macos) build, team `B9A88FL5XJ`, bundle `io.ungoogled-software.ungoogled-chromium`, It checks for a newer stable release on every installation or upgrade and on `--update-runtime`, never in the background ([runtime](CHROMIUM_RUNTIME.md)). An explicit `--chromium` pin opts out and is kept across upgrades until `--managed` is given.

### AB-08 decision

Use [standalone setup and rollback](AGENT_SETUP.md) for opt-in evaluation. Keep the existing desktop browser routes usable. Switch the launcher back to the prior version if a profile, tool list or takeover check fails. Stop new work and resolve pending effects before switching. Preserve the old runtime and user data. A successful switch of executables does not prove data downgrade compatibility.

| Caller | During evaluation | Before retirement |
| --- | --- | --- |
| MCP clients using the four existing engines | Keep existing tools and explicit selectors. Test new setup in a fresh client. | Check session identity, sign-in and consent, publish migration notices and get owner review. |
| Terminal scripts and TUI | Existing CLI and schema v2 keep their Chromium meaning. Use the [WebKit terminal](WEBKIT_TERMINAL.md) for WebKit sessions. | Check scripts using tab IDs, profiles, capture and control against the [ledger](CAPABILITY_LEDGER.md). |
| BrowserHub menu, extension and native host | Leave the installed host, manifest and extension intact. Choose one daemon home for connected clients. | Verify menu recovery and handoff on a clean machine. Preserve the option to return to a signed-in desktop browser. |
| MacPilot browser clients | No installation or tool removal here. | Handle MP-1 separately after BH-6 and owner review. |

Production promotion remains on hold for the Chromium distribution decision, clean-machine evidence, outstanding ledger cases and the owner's decision on observable automation. No migration copies cookies from a personal browser. No release, destructive cleanup or change to existing user defaults is implied by these tests.
