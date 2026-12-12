# Chrome Parity Gap Analysis

Status: draft for the coordinating session, 2026-12-12. Baseline: `main` at `3a92793`.

Goal: raise `froloth-browser` to Chrome level as a browser that draws a virtual screen, is driven by
terminal, MCP and CLI commands, and stays watchable and usable by a person in the terminal. `TerminalUI`
(sibling repository `../TerminalUI`) is the UI engine.

Paths are relative to `Sources/` in this repository; `TUI:` paths are relative to
`../TerminalUI/Sources/TerminalUI/`. Size: S = up to a day, M = a few days, L = a week or more.

## Relocation check

- Moved checkout builds and tests through `eyebuild xcodebuild relocate-check` with the `FrolothBrowser`
  scheme. `TerminalUI` resolved from the new sibling path. 553 tests in 6 bundles passed, 0 Swift warnings.
- Not run: `ABChromiumTests` and `ABEndToEndTests` (`-skip-testing`), because they launch Chrome and the
  workspace rule requires the coordinating session's approval for browser checks on the shared Mac.
- The git-ignored `FrolothBrowser.xcworkspace/xcuserdata/<user>.xcuserdatad/WorkspaceSettings.xcsettings`
  pinned DerivedData to an unmounted volume, which broke Xcode package resolution; it was re-pinned with
  `eyebuild xcode-pin`.

## (a) Human-facing terminal browser

| Feature | State | Evidence | Missing TerminalUI capability | Size |
| --- | --- | --- | --- | --- |
| Tabs | partial | Header chips per tab, active one bold and underlined (`ABTUI/HeaderViews.swift:18-35`); `:tab tN/new/close` (`ABTUI/TUICommandLine.swift:162-185`). No tab keys in `characterCommands` (`ABTUI/BrowserTUIState+Input.swift:49-56`), chips clipped by `.lineLimit(1)` with no overflow (`HeaderViews.swift:26`), no switcher list. | Tab strip with horizontal overflow; list selection binding for a switcher | S–M |
| Bookmarks | absent | `grep -rni bookmark Sources` finds nothing. | List selection binding (otherwise none) | M |
| History | partial | Back and forward via `[`, `]`, `:back`, `:forward` (`BrowserTUIState+Input.swift:51`, `TUICommandLine.swift:38`). No history list or search. Not persisted: the TUI opens its session without a profile (`froloth-browser/TUICommand+Bootstrap.swift:93`) and such profiles are deleted on close (`ABDaemon/SessionManager.swift:63-64`). | List selection binding | M |
| Downloads | partial (daemon only) | Saved to `<home>/sessions/<id>/artifacts/downloads` (`ABCore/AppPaths.swift:52-53`); `DownloadRecord` carries received and total bytes (`ABCore/StorageModels.swift:106-118`); `download.list`/`download.wait` (`ABDaemon/Router+Transfers.swift:10-19`). No TUI panel. | None (`ProgressView` exists, `TUI:Controls/Informational.swift:3-27`) | S–M |
| Zoom | absent | Pixel mode fits the frame to the pane (`ABTUI/PaneViews.swift:169`, `ABTUI/PixelGeometry.swift:83`); device scale only in agent `emulate viewport`. Reader text size is the terminal font. | Pixel: none. Reader: text sizing (OSC 66), Kitty-only | S pixel / L reader |
| Find in page | partial | `/` and `:find` run on Return only (`BrowserTUIState+Input.swift:250-251`); whole-line match and highlight (`ABTUI/TUISearchAndHints.swift:105-111`, `ABTUI/ReaderViews.swift:110,119`); `n`/`N` with "match i/n" (`TUISearchAndHints.swift:84-95,122`). Pixel mode refuses search (`TUISearchAndHints.swift:68-70`). | None for incremental and substring highlight (`Text` concatenation suffices) | S reader / M pixel |
| Autocomplete | absent | Omnibox only chooses URL or search (`ABTUI/OmniboxResolver.swift:18-37`). No suggestions, form autofill or password manager; profile is ephemeral. | Anchored popover or completion dropdown (`overlay` cannot anchor to a field, `TUI:Layout/BoxModifiers.swift:196`) | M omnibox / L autofill |
| Settings | partial | CLI flags `--mode`, `--graphics`, `--hide-logs` (`froloth-browser/TUICommand.swift:44-51`) and environment variables (`OmniboxResolver.swift:21`). Theme hard-coded (`ABTUI/TUITheme.swift:6-19`). No config file in `AppPaths`, no settings UI; runtime `:graphics`, `:images`, `:focus` not persisted. | None (`Toggle`, `Picker` exist) | M |
| Forms | partial | Text roles edited on the prompt line (`ABTUI/SemanticTree.swift:34,70-75`); password via `SecureField` (`HeaderViews.swift:279`); textarea in a 4-line drawer (`ABTUI/FormWidgetViews.swift:63-78`); select in a 5-row inline popover, single value only (`ABTUI/BrowserTUIState+Forms.swift:19-30,68-116`); checkbox and radio as `[x]`/`(●)` (`ABTUI/ReaderBuilder.swift:23-24,226-229`). Date, range and color get a click only. No file upload path in the TUI. | Multi-line `TextEditor`; anchored popover for select, date and file prompts | M |
| Tables | partial | Data tables emitted as `│ a │ b │` without column alignment (`ABTUI/ReaderBuilder.swift:106-113`) and wrapped like prose (`ABTUI/ReaderDocument.swift:236`); layout tables flattened (`ABTUI/ReaderBuilder+Tables.swift:17-25`). | Table or column-width layout usable inside the line-based reader; horizontal scroll within a table | M |
| Images | partial | Fixed 8-row reader slots (`ABTUI/ReaderImageSlot.swift:46-52`), Kitty or half blocks (`ABTUI/ReaderImageView.swift:84-89`). Pixels cropped from one viewport screenshot (`froloth-browser/TUICommand+Images.swift:27`), so off-viewport images fail (`ReaderImageSlot.swift:127-147`). | Partial (source-rect) Kitty placement: a clipped `KittyImage` is not drawn (`TUI:Controls/Canvas.swift:123`) | M |
| iframes | partial | Snapshot merges frames including OOPIFs (`ABChromium/SnapshotCollector.swift:4`); reader shows `[frame: name]` then content (`ReaderBuilder.swift:118-120`). | None | S |
| Video | partial | Pixel screencast only (`ABTUI/PaneViews.swift:137-180`); nothing in reader mode. | None (controls can be page-side) | M |
| PDF viewing | absent | Only print-to-PDF export (`ABDaemon/Router+Transfers.swift:78`). | None if rendered through the image path | L |

## (b) Agent surface (CLI and MCP) compared with CDP

The MCP server generates 70 tools one to one from `RPCMethod` (`ABProtocol/Methods.swift:4-76`, 72 cases
minus `hello` and `events.subscribe`, `ABMCP/MCPToolCatalog.swift:9`). A new capability therefore needs a
descriptor, a router handler and a CLI command, but no MCP code. CLI-only: `replay`, `events --watch`, `tui`,
`schema`, `install`, `mcp`.

| Area | State | Evidence | Missing commands | Size |
| --- | --- | --- | --- | --- |
| Navigation, tabs, snapshot, console, cookies, local/session storage, downloads, dialogs | done | `ABChromium/BrowserPage.swift:169,216`; `ABChromium/BrowserTabs+Discovery.swift:98`; `ABChromium/SnapshotCollector.swift:141`; `ABChromium/BrowserPage+Telemetry.swift:48`; `ABChromium/BrowserPage+Storage.swift:48,81,97`; `ABChromium/BrowserDownloads.swift:42`; `ABChromium/BrowserPage+Dialogs.swift:46` | `open --referrer/--wait-until`, `cookie set --expires`, download cancel, dialog auto-rule on `session open` | S |
| DOM query | partial | `get` url/title/text/value/html/attr/count (`ABProtocol/CommandCatalog+Descriptors.swift:337`) | `get box`, `get style`, `query` (all matches) | S |
| Input | partial | click, press, hover, select, drag, scroll via `Input.dispatch*` | agent x/y click and move (only the lease holder has `control.humanInput`), modifier+click, keydown/up, check/uncheck, focus, touch | S–M |
| JS evaluate | partial | Main frame with awaitPromise (`ABChromium/BrowserPage.swift:265`) | `eval --frame`, `eval` with `@eN` argument, init scripts, exposed bindings | M |
| Network list and HAR | partial | `HARBuilder` with size and MIME only, zero timings (`ABProtocol/DiagnosticsMethods.swift:201`); no `Network.getResponseBody` | `network body <id>`, HAR bodies and real timings | M |
| Interception | partial | block, mock, continue (`ABChromium/BrowserPage+InterceptionAndEmulation.swift:57-98`) | header/URL/body rewrite, mock body from file, response stage, extra headers | M |
| Throttling and offline | absent | no `Network.emulateNetworkConditions` | `emulate network`, `emulate cpu` | S |
| IndexedDB, Cache Storage, storage state | absent | no `IndexedDB.*`, `CacheStorage.*` | `storage idb ...`, `state save/load` | M |
| Screenshots and PDF | partial | PNG viewport or full page (`ABChromium/BrowserPage.swift:299-302`); PDF landscape and background only (`ABChromium/BrowserPage+DownloadsAndPDF.swift:74`) | element or clip screenshot, JPEG/WebP; paper, margins, ranges, header/footer | S |
| Frames | partial | OOPIF auto-attach (`ABChromium/BrowserPage+Attachment.swift:71,154`); `snapshot --scope @fN` | `frame list`, `--frame` on `eval`/`wait` | S–M |
| Emulation | partial | viewport and UA only; locale fixed by `--lang=en-US` (`ABChromium/ChromiumLauncher.swift:56`) | geolocation, timezone, locale, color scheme and media features, touch, device presets | M |
| Performance | partial | tracing only (`ABChromium/BrowserTracing.swift:37`) | `Performance.getMetrics`, web vitals, coverage, heap snapshot | M–L |
| Permissions | absent | no `Browser.grantPermissions` | `permission grant/reset` | S |
| HTTP basic auth | absent | `Fetch.enable` without `handleAuthRequests` (`BrowserPage+InterceptionAndEmulation.swift:57`) | `auth set --secret-env` | S–M |
| Service workers | absent | no `ServiceWorker.*` | `sw list/unregister`, bypass | M |
| Browser contexts | partial | one browser and profile per session only | `Target.createBrowserContext` contexts inside one browser | M |
| Wait conditions | done | `froloth-browser/PageQueryCommands.swift:57-95` | network idle, request/response URL, console message, popup | S |
| File chooser | partial | `DOM.setFileInputFiles` on a known input (`ABChromium/BrowserPage+DownloadsAndPDF.swift:52`) | `Page.setInterceptFileChooserDialog` | S |
| Clipboard, extensions, certificates, proxy | absent | launcher has no `--load-extension` or proxy flags (`ABChromium/ChromiumLauncher.swift:43-61`) | `clipboard read/write`, `session open --extension`, ignore cert errors, proxy | S–M |

Agent items that also touch the human view: HTTP basic auth and file chooser need a person-facing prompt
during takeover; permission prompts need one if they go to a person instead of a fixed rule.

## Proposed priorities

1. **Daily-use parity without new TerminalUI primitives.** Persistent TUI profile and config file (unblocks
   history, bookmarks and settings); tab keys and a tab switcher; incremental find with substring highlight;
   downloads panel with progress; pixel zoom through CDP. Agent side: `emulate network`, `permission grant`,
   HTTP basic auth, element and clip screenshots plus PDF options, `network body`, `eval --frame` and element
   arguments, agent coordinate input, extra wait conditions.
2. **Features that need TerminalUI primitives.** Omnibox autocomplete from history and bookmarks; bookmark and
   history lists; aligned tables; reader images outside the viewport (per-image capture plus partial Kitty
   placement); multi-line textarea editing; date and file prompts. Agent side: emulation suite, IndexedDB and
   storage state, interception rewrite, HAR bodies and timings, browser contexts.
3. **Large items.** Reader text zoom (OSC 66), form autofill and password manager, PDF viewer, video
   controls, performance metrics and coverage, service workers, extensions.

## Requests for TerminalUI

Ordered by the tier that needs them. The release of `onScrollOffsetChange` (unpushed `a9a501c`, planned
`v0.2.2`) comes first because `ABTUI/ReaderViews.swift:49` already uses it.

1. List selection binding with keyboard navigation (tier 1–2: tab switcher, history, bookmarks, downloads).
2. Anchored popover or menu positioned at a view's frame (tier 2: omnibox completion, select, date and file
   prompts, context menu).
3. Multi-line `TextEditor` (tier 2: textarea).
4. Partial `KittyImage` placement with a source rectangle when clipped (tier 2: scrolling reader images).
5. Tab strip or horizontal `ScrollView` with overflow and `scrollTo` (tier 1–2).
6. Column-width table layout usable in a line-based lazy list (tier 2).
7. OSC 8 hyperlinks and OSC 52 clipboard write (tier 2: copy URL, open link in host).
8. OSC 66 text sizing where the terminal supports it (tier 3: reader zoom).

## Hard-coded `/Volumes/eyedisk` paths (applied)

| Location | Proposal |
| --- | --- |
| `Package.swift:32-35` | Delete the `localToolsPath` fallback. The sibling `../TerminalUI`, `TERMINAL_UI_PATH` and `TERMINAL_UI_GIT_URL` already cover every case, and the workspace rule forbids committed absolute paths. |
| `scripts/package-release.sh:5,15,38-39,51-53` | Drop `EYEDISK` and its mount guard; set `staging_root="$(eyebuild dir release-staging)"` and `TMPDIR="$staging_root/tmp"`. `eyebuild` already refuses to run when its build volume is missing. |
| `scripts/measure-cli-latency.sh:40` | `export TMPDIR="$(eyebuild dir latency-tmp)"` and remove that purpose in `cleanup`. |
| `AGENTS.md:18`, `README.md:26,35-36,204` | Remove volume names; say build outputs stay in `eyebuild`-managed directories, and use `eyebuild dir tmp` where a `TMPDIR` is needed. |
| `FrolothBrowser.xcworkspace/xcshareddata/xcschemes/FrolothBrowser.xcscheme` (test and launch actions) | Remove the `TMPDIR` override so tests use the system temporary directory; daemon socket paths there stay under the `sun_path` limit. |
| Local, not committed: `FrolothBrowser.xcworkspace/xcuserdata/.../WorkspaceSettings.xcsettings` | Re-pinned with `eyebuild xcode-pin FrolothBrowser.xcworkspace`. |

`scripts/` and `Scripts/` are the same directory on the case-insensitive volume; only `scripts/` is tracked.
