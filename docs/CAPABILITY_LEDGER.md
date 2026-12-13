# Browser capability ledger

Scope: [agent-first plan](AGENT_BROWSER_PLAN.md), starting at d4b98c7. The target columns refer to independent Chromium and WebKit without extensions. Existing Chrome, Safari, CLI or mock results alone cannot certify these targets. [Terminology](GLOSSARY.md) · [Release requirements](MIGRATION_PLAN.md)

## Inventory and evidence

[Current MCP source](../Sources/BrowserKit/MCP.swift) defines 20 actions and four selectors. [CLI schema v2](../Tests/Fixtures/schema-v2.json) records 73 commands. These are interface counts, not successful browsing tests. The old routes remain the comparison baseline. Add one evidence row per action, backend, interface and presentation mode. Keep mixed outcomes separate. Target cells name the checks that ran. Any subcase without evidence remains unmeasured. See the run notes below before relying on a result.

| ID | Task and existing MCP actions, if any | Observable check | Chromium | WebKit |
| --- | --- | --- | --- | --- |
| C01 | Navigation: `open`, `navigate`, `back`, `forward`, `reload` | Follow a redirect and verify the final origin, history position and reload state. | redirect, link, history, reload | redirect, link, history, reload |
| C02 | Tabs and windows: `tabs`, `select_tab`, `close_tab` | Open two equal URLs, switch and close by identity. The other tab survives. | pass | pass |
| C03 | Semantic reading: `page`, `wait` | Find a delayed named control, read a delta, change the document and reject stale references. | delayed button, stale ref | delayed button, stale ref |
| C04 | Input: `click`, `fill`, `key` | Check Korean composition, focus, drag, guarded input, one submission and zero covered clicks. | trusted fill, key, covered refusal, single POST | visible only. Trusted fill, key, covered refusal, single POST |
| C05 | Script and pixels: `js`, `screenshot` | Verify isolated evaluation and image size. Refuse capture during private entry. | isolated globals, JPEG, private refusal | isolated globals, JPEG, private refusal |
| C06 | Inspection: `network`, `response_body`, `console` | Correlate a fixture request with its response and console entry. Redact secrets. Test WebSocket and service worker cases separately. | request observed. Console unsupported | unsupported |
| C07 | Storage: `cookies` | Verify a nonsecret marker across restart and its absence in another profile and private context. | pass | pass |
| C08 | Lifecycle: `quit` | Shut down one owned session, preserve unrelated sessions and verify cleanup after a crash. | quit, daemon crash, cleanup | quit, daemon crash, cleanup |
| C09 | Human handoff | Run AB-05 with a draft and two clients. Prove exclusive control and no duplicate effects. | PTY and mock password | PTY and window control. Manual entry pending |
| C10 | File transfer and documents | Upload a fixture, verify download hash, cancel safely, open PDF and check print preview without printing. | upload, download, PDF export | not measured |
| C11 | Authentication | Exercise a test account flow with manual approval and cancellation. Record OAuth, MFA, WebAuthn and passkeys separately. | mock private field only | handoff only |
| C12 | User data | Verify bookmarks, history, autofill consent and reader view in an isolated profile. | not measured | not measured |
| C13 | Permissions and privacy | Deny a prompt. Verify origin and profile isolation, sandbox boundaries and no secret disclosure. | origin, profile, private reads | origin, profile, private reads |
| C14 | Media | Test playback, picture-in-picture and WebRTC permission denial. Record lawful DRM availability separately. | local audio ended | local audio ended |
| C15 | Provisioning and discovery | Clean Mac without Chrome extensions or installed Chrome. Start from fresh MCP clients and terminal, then upgrade and roll back. | discovery and rollback. Clean Mac blocked | discovery and rollback. Clean Mac blocked |

## Recording a run

Use `pass` only for an observed match. Record `fail` for a mismatch, `blocked` for an unmet prerequisite, `unsupported` for a confirmed capability gap, and `not measured` otherwise. An expected refusal can pass its own negative test without proving the positive operation. A group passes only when every required subcase passes. Keep a gap visible until an explicit scope decision.

### AB-01 reference run

2026-12-13, macOS 27.2.1 arm64, standalone BrowserHub 0.2.1 Release. Local HTTP fixture in [agent-browser-check.py](../scripts/agent-browser-check.py) with the repository static and queue pages. One fresh daemon and private profile per sample, no extension. MCP over stdio, standalone CLI and a PTY in one home. Cold time covers open and first full read after MCP discovery. Warm times cover eight sequential full reads in that same process. Bytes count UTF-8 text only. The runs do not establish a speedup.

| Legacy automated_chrome runtime | Cold ms (1) | Warm min / median / max ms (8) | Page bytes | Owned processes after cleanup |
| --- | ---: | --- | ---: | ---: |
| Google Chrome 159.0.8154.58 | 1139.7 | 1.74 / 2.515 / 6.45 | 5095 | 0 |
| Chromium 161.0.8217.0 build 1770929 | 2984.2 | 1.54 / 2.81 / 6.52 | 5095 | 0 |

Both read example.com and kept the draft across takeover. A repeat on pinned Chromium took 31.23 s to refuse navigation during human control. The PTY entered a random 24-character fixture value. The page confirmed its length. Terminal output, page text, events and checked log files omitted the value. A separate lost-reply run recorded one POST and an uncertain effect. The fixture does not retry. Deliberately adding an expected action to the test failed with `MCP action contract mismatch`.

The development Chromium snapshot failed strict macOS bundle verification (`code has no resources but signature indicates they must be present`). It was used only with disposable profiles. The [runtime provisioner](CHROMIUM_RUNTIME.md) rejects it in distribution mode. Neither digest verification nor successful page tests qualify it for release.

### AB-02 through AB-06, independent backends

Run on the same Mac with an uncommitted Debug build based on d4b98c7, Chromium 161.0.8217.0 and the system WKWebView (WebKit 22625.2.8.11.9). No extension or login. Use the [replay commands](AGENT_BROWSER_PLAN.md#repeatable-checks) and the runner in the same checkout. A page read is a full read and uses the default text limit. Cold samples exclude discovery and capability queries. RSS is one sample of the daemon after the warm reads. It excludes the renderer, browser and other helper processes. The Release reference and Debug runs cannot establish performance gains.

Runner SHA-256 prefix `0e8178ff7400`, browserctl SHA-256 prefix `3f840f99275b`, 2026-12-13. One private session per row.

| Backend | Cold ms (1) | Warm min / median / max ms (8) | Page bytes | Daemon RSS KiB | Refused navigation during takeover ms (1) |
| --- | ---: | --- | ---: | ---: | ---: |
| Chromium | 851.3 | 5.06 / 5.65 / 7.61 | 5243 | 21744 | 0.8 |
| WebKit visible | 450.7 | 1.01 / 1.155 / 1.23 | 5023 | 131440 | 1.1 |
| WebKit offscreen | 448.7 | 1.4 / 1.565 / 2.04 | 5025 | 131296 | not measured |

The following checks use MCP unless the row names a terminal or CLI. Chromium ran headless. WebKit used a visible window for live tests and offscreen windows for profiles and the separate offscreen check. Each successful invocation ended with zero owned browser and CLI processes and no forced cleanup.

| Cases | Evidence on both backends | Remaining limits |
| --- | --- | --- |
| C01–C03 | Opened the fixture, followed a redirect and a cross-origin link, read after back, forward and reload, and read example.com. Switched between two equal URLs and closed one by ID. Waited for a delayed button. A click using the prior document's ref failed after reload. | No exhaustive history-position, popup, multiple-window or delta coverage. |
| C04–C05 | Filled a draft with a trusted input event. ArrowLeft moved the caret one character. Clicked a button and read the result. The overlay blocked input. Screenshots returned JPEG data. An isolated script could not see the fixture's global variable. | No drag, Korean IME composition, full pixel or image size audit. On this Mac WebKit Tab did not move focus to the expected button. WebKit offscreen read and capture worked. Fill and click were refused. |
| C06 | Chromium recorded the accepted fixture request. WebKit returned typed unsupported errors for network, response body and console. | Body correlation, WebSockets and service workers not exercised. No console capture on these routes. |
| C07–C08 | Compared two named profiles with separate short-lived test markers and a private profile. After daemon restart the named profiles retained their own cookie and local storage. A second private session started empty. The cookies action showed a name without the marker value. | No claim about real login persistence, abrupt shutdown during a profile write or unrelated production sessions. WebKit profile storage is scoped by the canonical home and name. The tests redirected the macOS home too. |
| C09 | Two MCP clients produced A then B in a shared session. A wrong-session ref, an MCP takeover and a forged terminal field were refused. PTY takeover preserved the marker and draft. Agent navigation, page, screenshot and JS were refused. Handback invalidated the old ref. Closing a one-shot controller left the session paused. A different owner could not release without explicit terminal recovery. | The order check observes effects. It does not prove every possible interleaving. Only the Chromium terminal entered a mock password. WebKit requires a person to use its visible window. |
| C10–C11 | Chromium CLI uploaded the fixture and exported a PDF with a valid header. The downloaded bytes matched. A mock password was masked and omitted from page, event, terminal and log checks. | No WebKit transfer coverage, cancellation, print preview, OAuth, MFA, passkey or real account tests. WebKit does not detect human verification gates after writes. Stop and hand over to a person when such a gate appears. |
| C12–C14 | Origin two could not read origin one's marker. The local muted audio fixture reached its ended event on each backend. | Bookmarks, autofill, reader view, OS permission prompts, PiP, WebRTC and DRM remain unmeasured. Presence of a JavaScript API is insufficient. |

**Uncertain effects.** The fixture accepts one POST, then delays its response. The runner interrupts only the isolated daemon. Chromium was interrupted during a click. WebKit acknowledges native click dispatch before the page handler finishes, so the interrupted operation was a synchronous fixture POST via JS. Both clients reported uncertainty and the server received exactly one submission. The ordinary click case also delivered a single submission on each backend. Never infer server acceptance from a successful native event dispatch.

**Private entry.** On the legacy automated_chrome route reads of the page during human control now fail. Writes retain the old wait. The new routes refuse immediately. A person should finish private work and leave sensitive screens before handback. A masked page read and cookie name list do not restrict arbitrary JS once control returns. Scripts can read accessible form values and non-HttpOnly cookies. Do not request or log them. Use disposable profiles until the owner has reviewed these boundaries.

### AB-07 and AB-08, C15

An isolated ad-hoc menu build showed one WebKit session in the expanded popover with its name, offscreen mode, private profile and agent control. No page URL or title appeared in the row. Quit removed the owned processes. The UI check used macOS accessibility on the isolated process. The recovery wording was revised separately and unit tested.

Fresh Claude Code and Codex processes found the skill and connected MCP tool. The [installer exercise](../scripts/check-agent-plugin.py) installed a previous build, refused an incorrect digest and a held daemon lock, switched to the new build, repeated installation and switched back with a retained marker. Both binaries reported 0.2.1 and had distinct release IDs. No user configuration changed. This tests local discovery and launcher rollback, not model selection, profile migration between released versions, or an OS with no installed Chrome. See [setup](AGENT_SETUP.md) for compatibility and schema size. Production rollout and retirement remain blocked on owner review and the distribution, privacy and parity decisions.


**Final review.** All 851 Swift tests in 158 suites passed with the pinned runtime, with no skipped tests or warnings. Strict lint passed. A separate live regression check reproduced a conflicting presentation request navigating an existing Chromium session. The reviewed build refused both that change and a mismatched profile on each backend. The page, draft identifier and reference stayed the same. A session keeps its chosen presentation until it closes.

### Defaults and managed runtime, 2026-12-13 09:00 KST

browserctl SHA-256 prefix `85be468cfa73`, runner `532edd67bf7d`, macOS 27.2.1 arm64, signed and notarized ungoogled-chromium 159.0.8154.58. All 853 Swift tests passed. On real browsers, the profile runs on both backends, visible WebKit and headless Chromium with `--extended --public` and `--fault`, and the offscreen WebKit run passed, seven invocations in all. Each ended with zero owned processes. Through the installed launcher, MCP, CLI and batch calls without a selector reached the same Chromium draft. Sessions `live` and `Live` kept separate profiles on both backends. An offscreen WebKit window became visible on `control take` and hidden again on `control release`. On arm64 the automatic download, verification, installation, same-version update, manual pin preservation, `--managed`, rollback, and Claude Code and Codex discovery passed. Switching to a release newer than 159, Intel Macs and other macOS versions are not verified.

## Legacy route removal criteria

Approved 2026-12-13 with the [defaults](AGENT_BROWSER_PLAN.md#approved-direction-2026-12-13). Remove `apple_events`, `extension` or `devtools` only when all of the following hold, and record the evidence here:

1. Every C01–C15 subcase a caller of that route relies on passes on at least one independent backend, or has an explicit scope decision by the owner.
2. The caller inventory in [setup](AGENT_SETUP.md#caller-inventory-before-retirement) is migrated, and migration notices are published.
3. Install, upgrade and rollback of the replacement pass on a clean Mac.
4. The owner reviews the removal. MP-1 in mac-pilot stays a separate change.

The AB-02 through AB-06 rows above ran before these defaults. The runner keeps those rows comparable by passing `profile: "private"` and an explicit presentation. Its `--profiles` mode also checks the new defaults: a hidden session, its own persistent profile across a daemon restart, an empty profile for another session and for `Live`, refusal of a reserved name and of a profile or presentation change, and an empty explicit private context. These default checks passed in the 09:00 run above.
