# ADR 0006 — SwiftUI-Modeled Declarative Async TUI Split into Standalone `TerminalUI`

- **Status:** Accepted and Updated (Phase 4)
- **Date:** 2026-12-07

## Decision

The generic declarative terminal UI engine and POSIX/PTY terminal driver live in the standalone Swift 6 package
`TerminalUI` (exposing two library products: pure `TerminalUI` and boundary `TerminalDriver`), while `ABTUI` in
`froloth-browser` contains only browser-specific views, view models, and key/mouse bindings built on `TerminalUI`.

### Rationale

- Extracting `TerminalUI` (`View`, `@ViewBuilder`, `@State`, `@Binding`, `@Bindable` + `Observation`, `@Environment`,
  `@FocusState`, `PreferenceKey`, `Layout`, `ScrollView`, `List`, `TextField`, `SecureField`, `Canvas`, `KittyImage`,
  `SceneHostActor`, `RenderPipelineActor`, `TestRenderer`) and `TerminalDriver` (POSIX `termios`, `TIOCGWINSZ`,
  `SIGWINCH`, SGR-1006 mouse & bracketed paste input parser, `LiveTerminalDriver`, `TerminalHost`, `PtyPair`) into
  their own package keeps the framework reusable across projects and cleanly isolates Apple SwiftUI-faithful
  primitives from browser automation logic.
- `TerminalUI` and `ABTUI` both run entirely off `@MainActor` on background actors (`SceneHostActor` and
  `RenderPipelineActor`), using `Synchronization.Mutex` snapshot handoff, `withTaskGroup` grapheme-aware text shaping,
  latest-wins `DECSET 2026` synchronized diff commits, and zero idle polling timers.
- `PurityTests` keeps enforcing that `ABTUI` imports only `Foundation`, `Observation`, `Synchronization`, `ABCore`,
  `ABProtocol`, and `TerminalUI` — never `Darwin`/`Glibc`, `TerminalDriver`, NIO, `SwiftUI`, `AppKit`, or `@MainActor`.
