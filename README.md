# BrowserHub

Desktop browser automation for AI agents on macOS. BrowserHub reads and operates web pages in the user's own browsers through three engines, and serves them as a CLI (`browserctl`) and an MCP server (`browserctl mcp`).

| Engine | Browser | Gives |
| --- | --- | --- |
| `apple_events` | The user's own Chrome, other Chromium browsers or Safari, with their logins | Tabs, numbered page elements, click, fill and key as macOS input, JavaScript, readable cookies, window screenshot |
| `extension` | The user's own Chrome through the BrowserHub Chrome extension | Real mouse and key input, `await` JavaScript, network requests and response bodies, all cookies |
| `devtools` | A separate Chrome profile started by BrowserHub | Everything above without the user's logins, plus `quit` |

> **Status: migration in progress.** This repository is new. The browser engines are moving here from the `browser` tool of [mac-pilot](https://github.com/Froloth/mac-pilot) (`mac-cu`), the same way Xcode Simulator and Apple device automation moved to [GestureHub](https://github.com/Froloth/GestureHub). Until BrowserHub 1.0.0 is released, use the `browser` tool of mac-cu. The plan and its progress are in [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md).

## Try the apple_events engine

`apple_events` works in the browser you already use, with your logins. Turn on the browser's **Allow JavaScript from Apple Events** (Chrome: View > Developer; Safari: Settings > Advanced > Show features for web developers, then Develop). Without it, only the tab actions work.

```sh
swift build
.build/debug/browserctl tabs                       # Chrome by default
.build/debug/browserctl --browser safari page
.build/debug/browserctl --browser safari fill 3 "Ada Lovelace"
.build/debug/browserctl --browser safari click 4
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
.build/debug/browserctl --engine devtools open https://example.org
.build/debug/browserctl --engine devtools page
.build/debug/browserctl --engine devtools click 0
.build/debug/browserctl --engine devtools quit
```

Page scripts run only in an isolated world and input goes only through CDP `Input.*`, so nothing is left in the page. `console` and `verify` are not available, `js` runs in the isolated world (DOM only, not page variables), and `fill` does not choose options of select menus. `browserctl --help` lists the actions.

## Try the automated_chrome engine

`automated_chrome` is a headless Chrome per session that the BrowserHub daemon starts on first use (`--session`, default `default`). Sites can tell it is automated (`navigator.webdriver` is `true`, and the user agent says `HeadlessChrome`); every result says so. Use `apple_events` for anything that must not look automated. It shares the daemon's sessions, control lease and write queue with the commands in `froloth-browser/`, and works like `devtools`: page scripts only in an isolated world, input only through CDP `Input.*`.

```sh
.build/debug/browserctl --engine automated_chrome --session work open https://example.org
.build/debug/browserctl --engine automated_chrome --session work page
.build/debug/browserctl --engine automated_chrome --session work quit
```

As an MCP server (one `browser` tool: the mac-cu `browser` tool's arguments, plus the `automated_chrome` engine and its `session`):

```sh
claude mcp add browserhub -- "$PWD/.build/debug/browserctl" mcp
```

All sessions and `browserctl` runs go through one BrowserHub daemon, started on demand. It owns the Chrome and lets one session at a time run a write action on an engine; the others wait (`wait`, default 15 s), and the holder's result names who waits (`coordination.waiting`). `browserctl status` shows holders and queues.

## FrolothBrowser (being merged)

`froloth-browser/` holds [FrolothBrowser](https://github.com/Froloth/FrolothBrowser), imported with its Git history: a CLI, MCP server and terminal browser that drives its own headless Chrome. The root package builds its targets, and since BH-7.3 the `browserctl daemon` serves it too: `froloth-browser` starts and talks to the same daemon, and its write commands wait in the same FIFO queue (engine `automated_chrome`). BH-7 in [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md) moves its commands into `browserctl` step by step. It keeps one stated exception to the rules above: sites can tell that this Chrome is automated (`navigator.webdriver`, `HeadlessChrome`). It depends on Apple's SwiftNIO and Swift Argument Parser (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).

## Requirements

- macOS 26 or later, Xcode for building
- No third-party libraries in BrowserKit: Swift, the standard library and Apple frameworks only. Since BH-7.3 `browserctl` also links Apple's SwiftNIO through the merged daemon; the owner allows Apple Swift packages. Third-party packages stay out.

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE). Code moved from mac-pilot keeps its attribution; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

한국어: [README.ko.md](README.ko.md)
