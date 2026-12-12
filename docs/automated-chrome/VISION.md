# Vision: `froloth-browser`

## Objective

Build a **complete CLI/terminal agentic browser** in **Swift** — capable of driving real modern web applications reliably from the terminal, exposing deterministic machine-readable state and actions for AI agents, and offering a first-class terminal UI (TUI) / CLI experience for human operators.

## Core Design Goals

1. **Real-Web Completeness**
   - Full support for modern HTML/CSS/JS, SPAs, authentication flows, cookies/storage, downloads/uploads, network/console inspection, dialogs, frames/Shadow DOM, and multi-tab/context isolation.
2. **Agent-First Primitives**
   - Compact, deterministic semantic snapshots (Accessibility tree + interactive element refs `@e1`, `@e2`, ... + structural Markdown/text extraction) optimized for low token usage and high action reliability.
   - Composable, scriptable CLI commands (`open`, `snapshot`, `click`, `fill`, `type`, `press`, `wait`, `eval`, `network`, `console`, `screenshot`, `pdf`, `session`, etc.) with structured JSON/NDJSON output and predictable exit codes.
   - Persistent background daemon / session manager (Unix domain socket / JSON-RPC and optional MCP server bridge) so multi-step agent sessions remain fast and stateful without cold-starting the browser on every command.
3. **Human-Friendly Terminal Experience**
   - Optional interactive TUI mode for watching or taking over an agent session directly inside the terminal (URL bar, tab strip, readable page/DOM view, action log, live takeover for logins/2FA/CAPTCHAs).
   - Clean headless vs headed switching when visual debugging or human handoff is required.
4. **Swift-Native Architecture**
   - Swift 6 strict concurrency, clean module boundaries (CLI / TUI / Daemon / Protocol / Engine abstraction / Snapshotter).
   - macOS-first ergonomics, with clear evaluation of cross-platform portability where applicable.

## Architectural Decisions to Resolve First

The initial planning pass should analyze trade-offs and produce a concrete recommendation for:

1. **Browser Engine Backend Strategy**
   - **Option A — Chromium via CDP (Swift WebSocket/CDP client managing Chromium/Chrome/Edge)**: broadest real-web parity, network interception, CDP Accessibility/DOM/Input/Page domains, headless & headed modes, cross-platform Linux/macOS potential.
   - **Option B — Native WebKit (`WKWebView` / WebKitGTK / WebDriver)**: zero external Chromium dependency on macOS, native macOS Keychain/rendering integration, but weaker headless/network-interception/CDP-equivalent automation ergonomics and AppKit main-thread constraints.
   - **Option C — Engine-agnostic `BrowserEngine` protocol with CDP first (and optional WebKit adapter later)**.
2. **Process & Session Topology**
   - Stateless CLI thin client talking to a long-lived `froloth-browserd` daemon over Unix domain socket, supporting isolated named profiles/sessions (`--session <id>`), clean crash recovery, and idle/explicit teardown.
3. **Snapshot & Ref Model**
   - How interactive elements are indexed, deduplicated, scoped across iframes/Shadow DOM, and invalidated on navigation/DOM mutations.
   - Token budget controls (compact/full/diff snapshots, viewport filtering, readable text extraction).
4. **CLI + TUI + MCP Surface**
   - Command grammar, exit codes, `--json` schema stability, streaming events (`--watch` / NDJSON), interactive TUI rendering approach in Swift, and whether MCP server mode lives in the same binary (`froloth-browser mcp`).
5. **Security & Isolation**
   - Per-profile data directories, secret-safe logging, domain allow/block policies, download sandboxing, and human-in-the-loop pause points (never bypassing CAPTCHAs/auth gates).
6. **Phased Delivery & Verification**
   - Concrete MVP milestone (Phase 1) through full TUI + advanced agentic features (Phases 2–4), with deterministic local fixture-server integration tests.
