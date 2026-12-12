# ADR 0001: Chromium over CDP as the only backend

- Status: Accepted (2026-12-05)

## Context

`docs/VISION.md` asks for a choice between Chromium over CDP, native WebKit (`WKWebView`), and an
engine-agnostic `BrowserEngine` protocol with CDP first. The project rules forbid speculative abstractions.

`WKWebView` has no public API for http/https interception, response bodies, or reading the accessibility
tree from outside the page. Its script-dispatched events are untrusted, it has no true headless mode, it
requires the main thread, and it exists only on Apple platforms.

A protocol with one implementation would copy the shape of CDP and would have to be redesigned when a
second engine arrives.

## Decision

Implement Chromium over CDP only. Do not define a `BrowserEngine` protocol now.

Keep extraction cheap with module rules: `ABCore` and `ABProtocol` contain no CDP types; CDP knowledge
lives in `ABCDP` and `ABChromium`.

## Consequences

- A Chromium-family browser must be installed (or, from Phase 2, downloaded by `froloth-browser install`).
- A second engine requires extracting a protocol from the public surface of `ABChromium`. The candidates
  are WebDriver BiDi first, then `WKWebView`.
- The daemon needs no AppKit and no main-actor code, which keeps it portable to Linux.
