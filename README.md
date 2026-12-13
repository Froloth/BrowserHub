# BrowserHub

Desktop browser automation for AI agents on macOS. BrowserHub exposes four browser access routes through a CLI (`browserctl browser <action>`) and an MCP server (`browserctl mcp`). `browserctl` also carries the automated Chrome commands of the merged FrolothBrowser (`browserctl snapshot`, `browserctl har`, `browserctl tui`, …).

| Route (`engine`) | Browser | Gives |
| --- | --- | --- |
| `apple_events` | The user's own Chrome, other Chromium browsers or Safari, with their logins | Tabs, numbered page elements, click, fill and key as macOS input, JavaScript, readable cookies, window screenshot |
| `extension` | The user's own Chrome through the BrowserHub Chrome extension | Real mouse and key input, `await` JavaScript, network requests and response bodies, all cookies |
| `devtools` | A separate Chrome profile started by BrowserHub | Everything above without the user's logins, plus `quit` |
| `automated_chrome` | A headless Chrome per named session | Browser actions in the same session as the automated Chrome CLI and terminal UI |

**Design target.** The [agent browser plan](docs/AGENT_BROWSER_PLAN.md) describes using Chromium and WebKit without a Chrome extension. See the [glossary](docs/GLOSSARY.md) for terminology and the [capability ledger](docs/CAPABILITY_LEDGER.md) for verification status.

**Independent backends (experimental, AB-04).** Pass `backend: "chromium"` (a pinned Chromium from `BROWSERHUB_AUTOMATED_CHROME`, never the installed Chrome) or `backend: "webkit"` (a WKWebView in the daemon) instead of `engine`; under the standalone launcher a call without either uses Chromium. Sessions run without a window and keep a persistent profile derived from the session name (`bh-auto-…`; `profile: "private"` for none). No extension is used. The four legacy engines stay until the backends reach parity. Sites can tell the Chromium backend is automated. Setup, upgrade and rollback: [docs/AGENT_SETUP.md](docs/AGENT_SETUP.md) and [docs/CHROMIUM_RUNTIME.md](docs/CHROMIUM_RUNTIME.md).

**Handoff.** Only a person takes or returns control. Chromium: `browserctl tui --session live`, then `t` to take control and `h` to hand back. WebKit: `browserctl browser --backend webkit --session live control take` shows the window, work in it, then `control release` hides it again. Either way the agent reads the page again before its next input; writes that waited across a handoff are refused, not replayed.

> **Status: migration in progress.** This repository is new. The browser engines are moving here from the `browser` tool of [mac-pilot](https://github.com/Froloth/mac-pilot) (`mac-cu`), the same way Xcode Simulator and Apple device automation moved to [GestureHub](https://github.com/Froloth/GestureHub). Until BrowserHub 1.0.0 is released, use the `browser` tool of mac-cu. The plan and its progress are in [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md).

## BrowserHub menu bar app

Open BrowserHub.app or point your MCP server at `BrowserHub.app/Contents/MacOS/browserctl mcp`. The bundled daemon runs in the background until you quit it. Click the globe for an overview. Expand **Sessions** to see each connected tool session and PID. **Waiting** counts queued writes only. Expand it to see the active writer and waiting order for each engine. The popover updates while open. Press Escape to dismiss it or use **Quit BrowserHub** (⌘Q) to stop the daemon. A subsequent tool call can start it again.

- Under **Apple Events Permissions**, each row opens the corresponding macOS settings. Accessibility covers mouse and keyboard input, Screen Recording covers screenshots, and Automation is granted separately for each browser. For Apple Events page actions, enable “Allow JavaScript from Apple Events” in that browser.
- **Show Installer** reveals `install-extension.command` in Finder. **Setup Guide** expands the Chrome steps in place. Put the app at its final location before running that installer. It registers the app's own executable and prints the folder to load in Chrome. If the menu shows “Different host”, reload the extension after registration. Moving the app requires registering it again.
- **Switching from the standalone CLI** takes a little care. Use the same bundled executable for MCP, the Chrome host and CLI. When the old daemon owns the same home, the app cannot take over. Finish active sessions and let that daemon exit before opening the app. The separate installation below is for standalone use.

To build locally from a clean checkout (macOS 26+, Xcode, eyebuild), choose a new output directory:

```sh
eyebuild swift menu -- build -c release --product browserctl
output=$(mktemp -d)
bin=$(eyebuild swift menu -- build -c release --show-bin-path | tail -1)
scripts/package-app.sh "$bin/browserctl" "$output/BrowserHub.app"
```

SwiftPM consumes the [menu design tokens](docs/menu-design/DESIGN.md) directly. Packaging compiles the matching light, dark and increased-contrast colors into the app. After a design change, check `design-workbench sync-check --project docs/menu-design` and `design-workbench lint --project docs/menu-design`.

The default is local ad-hoc signing. For distribution, set `SIGN_IDENTITY` to a Developer ID Application identity and `NOTARY_PROFILE` to a stored notarytool profile. The packaging script submits only when that profile is supplied, waits and staples the ticket.

## Use the extension engine

`extension` works in your own Chrome profile, with your logins, through the BrowserHub Chrome extension (ID `mkdhchfcbldgnifojkannikdicnnakmd`) and its native messaging host `dev.browserhub.host` (`browserctl --native-host`). It can be installed next to the mac-cu extension; the two do not answer each other.

```sh
scripts/install-extension.sh        # installs a release browserctl, copies the extension, registers the host
```

Then, once, in the Chrome profile BrowserHub should use: `chrome://extensions` → Developer mode on → Load unpacked → `~/Library/Application Support/BrowserHub/chrome-extension`. The script installs `browserctl` as `~/Library/Application Support/BrowserHub/bin/browserctl`; register the MCP server with that file, as the script prints (the host serves only that executable). A file it replaces is kept as `<name>.bak-<time>`. The script changes no Chrome setting; `--uninstall` removes its files.

```sh
"$HOME/Library/Application Support/BrowserHub/bin/browserctl" browser --engine extension tabs
"$HOME/Library/Application Support/BrowserHub/bin/browserctl" browser --engine extension page
```

When BrowserHub first works in a tab, Chrome shows a bar saying that BrowserHub is debugging the browser. Cancel on that bar stops BrowserHub in that tab for the rest of the browser session; BrowserHub does not attach there again. After 5 idle minutes it detaches. With the extension in more than one Chrome profile, each profile has its own socket; on the command line name one with `--profile <id>` (the error lists them). The MCP `browser` tool has no profile argument, so for MCP keep the extension connected in one profile. Page scripts run only in an isolated world, input goes only through CDP `Input.*`, and `Runtime.enable` is never sent. In the local check with temporary profiles (`Tests/Fixtures/signals.html`) the extension added no globals, console changes, DOM attributes, untrusted events or CDP traces; `navigator.webdriver` was `true` there because of how the check loads the extension, and the measurement in a normally started Chrome is still to be done.

## Try the apple_events engine

`apple_events` works in the browser you already use, with your logins. Turn on the browser's **Allow JavaScript from Apple Events** (Chrome: View > Developer; Safari: Settings > Advanced > Show features for web developers, then Develop). Without it, only the tab actions work.

```sh
swift build
.build/debug/browserctl browser tabs                       # Chrome by default
.build/debug/browserctl browser --browser safari page
.build/debug/browserctl browser --browser safari fill 3 "Ada Lovelace"
.build/debug/browserctl browser --browser safari click 4
```

Pages cannot tell that BrowserHub is there:

- Page scripts are single expressions that keep nothing in the page: no globals, attributes or wrapped functions. BrowserHub keeps the element numbers and finds an element again by its place in the page and a hash of its tag, labels and link; if it changed, the action is refused before any input.
- `click`, `fill` and `key` are macOS mouse and key events at the element's place on screen. The browser window must be uncovered there: a covered element, another window over the browser, a hidden tab or a zoom that BrowserHub cannot map is refused before any input. The pointer moves and the browser comes to the front, as when a person clicks.
- `page` and Chrome `js` read the front tab at that moment. `click`, `fill` and `key` go only to the window whose page BrowserHub read last: with no `page` read yet, with another window in front, or when BrowserHub cannot read which window is in front (it reads only the window's ID), the action is refused before any input; read the page again with `page`.
- Chrome runs these scripts in an isolated world, and `js` there sees the DOM only; code that adds a global is an error, and the global is removed. Safari runs them in the page's main world, so `js` is refused in Safari; reading pages and input still work.
- `console` is refused (it would need a wrapper in the page), and `quit` is for `devtools` only.

The app that runs BrowserHub needs Automation (for the browser), Accessibility (to find the page on screen and post input) and, for `screenshot`, Screen & System Audio Recording permission. Typing needs an ASCII input source such as ABC; with an input method such as Korean selected, `fill` is refused.

## Try the devtools engine

`devtools` is for debugging: a separate Chrome profile on a loopback debugging port, which pages can notice (`navigator.webdriver` is `true`).

```sh
swift build
.build/debug/browserctl browser --engine devtools open https://example.org
.build/debug/browserctl browser --engine devtools page
.build/debug/browserctl browser --engine devtools click 0
.build/debug/browserctl browser --engine devtools quit
```

Page scripts run only in an isolated world and input goes only through CDP `Input.*`, so nothing is left in the page. `console` and `verify` are not available, `js` runs in the isolated world (DOM only, not page variables), and `fill` does not choose options of select menus. `browserctl --help` lists the actions and the commands.

## Try the automated_chrome engine

`automated_chrome` is a headless Chrome per session that the BrowserHub daemon starts on first use (`--session`, default `default`). Sites can tell it is automated (`navigator.webdriver` is `true`, and the user agent says `HeadlessChrome`); every result says so. Use `apple_events` for anything that must not look automated. It shares the daemon's sessions, control lease and write queue with the automated Chrome commands below, and works like `devtools`: page scripts only in an isolated world, input only through CDP `Input.*`.

```sh
.build/debug/browserctl browser --engine automated_chrome --session work open https://example.org
.build/debug/browserctl browser --engine automated_chrome --session work page
.build/debug/browserctl browser --engine automated_chrome --session work quit
```

As an MCP server (one `browser` tool: the mac-cu `browser` tool's arguments, plus the `automated_chrome` engine and its `session`):

```sh
claude mcp add browserhub -- "$PWD/.build/debug/browserctl" mcp
```

All sessions and `browserctl` runs go through one BrowserHub daemon, started on demand. It owns the Chrome and lets one session at a time run a write action on an engine; the others wait (`wait`, default 15 s), and the holder's result names who waits (`coordination.waiting`). `browserctl status` shows holders and queues.

## Automated Chrome commands

The commands of [FrolothBrowser](https://github.com/Froloth/FrolothBrowser), imported with its Git history (BH-7.1; the sources sit in the root `Sources/` and `Tests/` since BH-7.5b), are top-level `browserctl` commands since BH-7.4b. They drive the same per-session headless Chrome as the `automated_chrome` engine, through the same daemon and write queue, and add what the `browser` tool does not have: @eN refs from `snapshot`, HAR, traces, recording and replay, dialogs, downloads, human handover (`request-human`, `takeover`) and named profiles. The `froloth-browser` executable is gone; there is no compatibility name.

```sh
.build/debug/browserctl open https://example.org
.build/debug/browserctl snapshot
.build/debug/browserctl click @e3
.build/debug/browserctl tui                    # a terminal browser on the same sessions
```

Element numbers belong to `browserctl browser page`, @eN refs to `browserctl snapshot`. A call that mixes them, such as `browserctl click 3` or `browserctl browser click @e3`, is refused with the call to use. The same goes for a `browser` action at the top level, such as `browserctl tabs`. `browserctl daemon` runs the daemon; `browserctl daemon status` and `browserctl daemon stop` inspect and stop it.

Sites can tell this Chrome is automated (`navigator.webdriver`, `HeadlessChrome`). The commands depend on Apple's SwiftNIO and Swift Argument Parser (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). Their environment variables start with `BROWSERHUB_`: `BROWSERHUB_SESSION`, `BROWSERHUB_AUTOMATED_CHROME` (the Chrome to start), `BROWSERHUB_ALLOW_DOMAINS`, `BROWSERHUB_DENY_DOMAINS`, `BROWSERHUB_NO_EVAL`, `BROWSERHUB_SEARCH_URL` and `BROWSERHUB_CFT_MANIFEST_URL`. The old `FROLOTH_BROWSER_*` names are not read; setting one is an error that names the new one. Named profiles of the old `froloth-browser` home are copied into the BrowserHub home when the daemon starts, and the old folder is left in place. Every command, the schema, the architecture and the decision records are in [docs/automated-chrome/](docs/automated-chrome/README.md).

## Exit codes

`browserctl` keeps two tables, one per kind of call.

| Code | `browserctl browser …`, `--batch`, a leading `--engine` | Automated Chrome commands |
| --- | --- | --- |
| 0 | Success | Success |
| 1 | The browser tool's error (`isError`) | Action failed |
| 2 | – | Usage error (also a mixed call) |
| 3 | – | Timeout |
| 4 | – | Target not found |
| 5 | – | Navigation failed |
| 6 | – | Blocked by policy |
| 7 | – | A person is needed |
| 8 | – | Session error |
| 9 | – | Browser error |
| 10 | – | Daemon error |
| 64 | Usage error (also a mixed call) | – |
| 130 | – | Interrupted |

## Requirements

- macOS 26 or later, Xcode for building
- No third-party libraries in BrowserKit: Swift, the standard library and Apple frameworks only. Since BH-7.3 `browserctl` also links Apple's SwiftNIO through the merged daemon; the owner allows Apple Swift packages. Third-party packages stay out.

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE). Code moved from mac-pilot keeps its attribution; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

한국어: [README.ko.md](README.ko.md)
