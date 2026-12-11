# BrowserHub

Desktop browser automation for AI agents on macOS. BrowserHub reads and operates web pages in the user's own browsers through three engines, and serves them as a CLI (`browserctl`) and an MCP server (`browserctl mcp`).

| Engine | Browser | Gives |
| --- | --- | --- |
| `apple_events` | The user's own Chrome, other Chromium browsers or Safari, with their logins | Tabs, numbered page elements, click, fill, JavaScript, console, readable cookies, window screenshot |
| `extension` | The user's own Chrome through the BrowserHub Chrome extension | Real mouse and key input, `await` JavaScript, network requests and response bodies, all cookies |
| `devtools` | A separate Chrome profile started by BrowserHub | Everything above without the user's logins, plus `quit` |

> **Status: migration in progress.** This repository is new. The browser engines are moving here from the `browser` tool of [mac-pilot](https://github.com/Froloth/mac-pilot) (`mac-cu`), the same way Xcode Simulator and Apple device automation moved to [GestureHub](https://github.com/Froloth/GestureHub). Until BrowserHub 1.0.0 is released, use the `browser` tool of mac-cu. The plan and its progress are in [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md).

## Use the extension engine

`extension` works in your own Chrome profile, with your logins, through the BrowserHub Chrome extension (ID `mkdhchfcbldgnifojkannikdicnnakmd`) and its native messaging host `dev.browserhub.host` (`browserctl --native-host`). It can be installed next to the mac-cu extension; the two do not answer each other.

```sh
scripts/install-extension.sh        # builds .build/release/browserctl, copies the extension, registers the host
```

Then, once, in the Chrome profile BrowserHub should use: `chrome://extensions` → Developer mode on → Load unpacked → `~/Library/Application Support/BrowserHub/chrome-extension`. Register the MCP server with the same `browserctl` the script printed (the host serves only that executable). The script changes no Chrome setting; `--uninstall` removes its files.

```sh
.build/release/browserctl --engine extension tabs
.build/release/browserctl --engine extension page
```

When BrowserHub first works in a tab, Chrome shows a bar saying that BrowserHub is debugging the browser. Cancel on that bar stops BrowserHub in that tab for the rest of the browser session; BrowserHub does not attach there again. After 5 idle minutes it detaches. With the extension in more than one Chrome profile, each profile has its own socket; name one with `--profile <id>` (the error lists them). Page scripts run only in an isolated world, input goes only through CDP `Input.*`, and `Runtime.enable` is never sent, so the page sees no automation signal.

## Try the devtools engine

`devtools` is for debugging: a separate Chrome profile on a loopback debugging port, which pages can notice (`navigator.webdriver` is `true`).

```sh
swift build
.build/debug/browserctl --engine devtools open https://example.org
.build/debug/browserctl --engine devtools page
.build/debug/browserctl --engine devtools click 0
.build/debug/browserctl --engine devtools quit
```

Page scripts run only in an isolated world and input goes only through CDP `Input.*`, so nothing is left in the page. `console` and `verify` are not available, `js` runs in the isolated world (DOM only, not page variables), and `fill` does not choose options of select menus. `browserctl --help` lists the actions.

As an MCP server (one `browser` tool, the same arguments as the mac-cu `browser` tool):

```sh
claude mcp add browserhub -- "$PWD/.build/debug/browserctl" mcp
```

All sessions and `browserctl` runs go through one BrowserHub daemon, started on demand. It owns the Chrome and lets one session at a time run a write action on an engine; the others wait (`wait`, default 15 s), and the holder's result names who waits (`coordination.waiting`). `browserctl status` shows holders and queues.

## Requirements

- macOS 26 or later, Xcode for building
- No third-party libraries: Swift, the standard library and Apple frameworks only

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE). Code moved from mac-pilot keeps its attribution; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

한국어: [README.ko.md](README.ko.md)
