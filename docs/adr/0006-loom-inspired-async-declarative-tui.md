# ADR 0006: Declarative TUI with off-thread background rendering

- Status: Accepted (2026-12-07)

## Context

`agent-browser tui` (Phase 3) presents live accessibility snapshots (`@eN`), streaming console and network logs (`events --watch`), human takeover controls ([ADR 0004](0004-terminal-first-human-takeover.md)), and Phase 4 terminal screencast frames (`Page.startScreencast` over the Kitty graphics protocol). Three architectures were compared against `TelegramMessenger/Loom`:

1. Synchronous single-loop `reduce -> render`. Wrapping Korean and emoji text across a thousand accessibility nodes, recomputing layout, or chunking Kitty graphics runs on the same task that reads keyboard input, stalling `Esc`, `Ctrl+C`, focus navigation, and masked password typing.
2. Custom `.loom` source language and bytecode VM (`LoomCompiler`). `TelegramMessenger/Loom` compiles `.loom` files to `.loomb` documents because a macOS host app loads untrusted third-party plugins and live UI overrides without recompiling Swift. `agent-browser` ships only first-party screens inside one binary, so a custom parser and VM duplicate the Swift compiler and drop static type checks over `ABCore` models.
3. Native Swift 6 `@TUIBuilder` views paired with `TelegramMessenger/Loom` runtime concepts, UI-free reactivity, relayout boundaries, viewport list anchoring, and off-thread background rendering.

## Decision

Implement `ABTUI` on the third option with no third-party TUI library and no unsafe pointers (`Unsafe*Pointer`, `nonisolated(unsafe)`, and `swiftlint:disable` remain forbidden):

- **I/O-free `ABTUI` module.** `ABTUI` imports only `Foundation`, `ABCore`, and `ABProtocol`, enforced by `PurityTests`. Raw `termios`, `TIOCGWINSZ`, `SIGWINCH`, and descriptor reads and writes stay in `ABSystem`.
- **Declarative `@TUIBuilder` views and `SlotStore` reactivity.** Screens compose `TUIView` structs (`VStack`, `HStack`, `ZStack`, `Grid`, `ViewThatFits`, `ScrollView`, `List`, `Spacer`, `Divider`, `Text`, `TextField`, `SecureField`, `Button`) and two-way `$slot` bindings. `SlotStore` tracks read dependencies per expression and subtree with 64-bit word bitsets (`SlotMask`), drops writes where `newValue == oldValue`, re-evaluates only subtrees whose `SlotMask` matches changed slots, and shares constant leading modifier prefixes as one `Style`.
- **Async work inside `Action` closures only.** View `body` evaluation and layout are synchronous and pure (`await` never appears inside view expressions). Networked daemon calls run inside `Action` closures, where `exclusive: true` ignores duplicate triggers while suspended and deadlines or teardown cancel pending tasks.
- **Four-stage off-thread pipeline with latest-wins backpressure and no idle timers.**
  1. `ABSystem` input reader reads raw `termios` stdin and `SIGWINCH` without waiting on layout or RPC.
  2. `TUISessionActor` (off `@MainActor`) updates `SlotStore` from input events, `events --watch` `Source` streams, and `Action` completions, merges bursts inside one frame window, and schedules zero timers when idle.
  3. `TUIRenderActor` runs selective reconciliation, concurrent `withTaskGroup` grapheme-cluster text shaping (with a 4,096-entry monotonic width-range LRU cache), incremental `LayoutEngine` (relayout boundaries and `priority(n)` `O(n log n)` shrinking), lazy `List` realization (`lazyMargin` 1.5 viewports, `lazyKeep` 4 viewports, two-ended `O(edit)` keyed diff) with `TelegramMessenger/Loom` Longest Increasing Subsequence (LIS) viewport anchoring and `ScrollView(anchor: .bottom)`, `CellBuffer` painting, and `ANSIDiffEncoder` (`DECSET 2026` synchronized frames plus Phase 4 Kitty graphics chunks).
  4. `ABSystem` output writer flushes one pre-encoded `ANSIFrame` per commit and signals completion so `TUIRenderActor` skips stale intermediate generations and renders only the newest state.

## Consequences

- Typing, `Esc` handback, and masked password input stay decoupled from slow tree diffs, text wrapping, and image encoding.
- `TUITestDriver` tests view trees, cell goldens, update counters, and seeded `ListStabilityTests` without a terminal on an injected `Clock`, leaving one `pty` smoke test for `ABSystem`.
- Every lazy `List` needs a stable key (`FrameDocument` and `backendDOMNodeId` for accessibility rows, sequence ID for logs) so LIS anchoring keeps the visible row still when rows insert or resize above the viewport.
- A view DSL macro or bytecode interpreter can be added later only if user-authored TUI plugins become a product goal.
