# ADR 0007: Second browser engine and `BrowserEngine` extraction

- Status: Proposed (2026-12-07). Not yet confirmed by the owner.

## Context

ADR 0001 chose Chromium over CDP as the only backend and deferred an engine protocol until a second
adapter is funded. M4.3 asks for a review of that decision before the v1 schema freeze.

The current boundary:

- `ABCore` and `ABProtocol` contain no CDP type. Commands, params, results, error codes, and the frozen
  `schema-v1.json` are engine-neutral.
- `ABCDP` (wire protocol) and `ABChromium` (launch and drive) hold every CDP detail. `ABDaemon` uses the
  public surface of `ABChromium`: `ChromiumBrowser`, `BrowserTabs`, and `BrowserPage`.
- Several features depend on CDP domains with no equivalent elsewhere: `Accessibility.getFullAXTree` for
  snapshots, `Tracing.*` for `trace start|stop`, `Page.startScreencast` for the pixel view, `Network.*`
  and `Fetch.*` for `network`, `network har`, and `route`, and `DOM.describeNode` for the password checks
  that keep secrets out of snapshots and recordings.

## Options compared

| Criterion | Chromium CDP (current) | WebDriver BiDi | `WKWebView` |
| --- | --- | --- | --- |
| Engines reached | Chrome, Chromium, Edge | Firefox; Chrome through a BiDi mapper; Safari partly | WebKit on macOS only |
| Standard | Chrome-specific, versioned with Chrome | W3C draft, still growing | Apple framework API |
| Accessibility snapshot | Full AX tree with DOM node ids | Locate nodes by role and name; no full tree dump | No public API from outside the page |
| Network capture and interception | Events, headers, bodies, `Fetch` interception | `network.*` events and intercepts; body access newer and uneven | No interception of http/https |
| Tracing (`trace`) | `Tracing.start` / `Tracing.end` | None | None |
| Pixel screencast (Level 2 takeover) | `Page.startScreencast` | None; screenshots only | Snapshot of the view only |
| Trusted input | `Input.*` | `input.performActions` | Script events are untrusted |
| Cross-site frames | Auto-attached targets | Browsing-context tree hides process splits | Frame-targeted scripts only |
| Headless | Same binary, `--headless=new` | Engine-dependent | No true headless; needs an AppKit run loop |
| Platforms | macOS and Linux | macOS and Linux | macOS only |

Facts in this table come from the current code and the public protocol documents. The BiDi rows are not
measured against a real browser in this repository.

## Decision

Do not extract a `BrowserEngine` protocol now. Keep CDP as the single backend.

Extract it when one of these triggers occurs:

1. A second adapter is funded with an owner and a target engine.
2. A user need that CDP cannot meet becomes concrete, such as Firefox or WebKit parity testing, or a site
   that only works in Safari.
3. Chrome announces the deprecation of a CDP domain that a shipped command depends on.

When a trigger occurs:

- Extract the protocol from the methods of `ChromiumBrowser`, `BrowserTabs`, and `BrowserPage` that
  `ABDaemon` calls today, not from a new design. Put it in its own module so `ABDaemon` stops importing
  `ABChromium` directly.
- Give the protocol capability flags (`tracing`, `screencast`, `responseBodies`, `fullAccessibilityTree`).
  A command whose capability is missing fails with `engine_error` (exit code 9) and a hint; the frozen
  schema does not change.
- Evaluate WebDriver BiDi first, because it reaches Firefox on both platforms. Evaluate `WKWebView` second,
  because it is macOS-only and has no interception or accessibility tree.
- Keep the fail-closed secret rules engine-independent: an adapter that cannot tell whether a target is a
  password field reports it as protected.

## Consequences

- No speculative abstraction ships, as `AGENTS.md` requires.
- `trace`, the pixel view, and full snapshots stay Chromium-only. A second engine would start with a
  smaller command set.
- Because the schema is engine-neutral, adding an engine later does not break `schema-v1.json`, the CLI,
  or the MCP tools.
- The cost of extraction grows with each `ABChromium` method `ABDaemon` uses. Review this ADR at each
  phase boundary.
