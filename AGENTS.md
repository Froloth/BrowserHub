# froloth-browser Working Rules

`froloth-browser` is a Swift-based, full-featured CLI/terminal agentic browser. See `docs/VISION.md` for scope and architectural axes.

## Engineering Standards

- Target Swift 6 language mode with strict concurrency and zero compiler warnings.
- Write unit and integration tests with `swift-testing`.
- Keep core state machines, protocol codecs, snapshot normalizers, and action planners as pure value types; push browser-engine, terminal, filesystem, and process I/O to explicit boundary modules.
- Validate all external inputs (URLs, selectors, IPC frames, cookies, filesystem paths) at boundaries using typed errors.
- Avoid speculative abstractions or premature wrappers until the architecture plan is approved.

## Build & Test Workflow

- `Package.swift` is the single source of truth for targets, dependencies, and Swift 6 `strict` flags (preserving Linux CI), while `FrolothBrowser.xcworkspace` (shared scheme `FrolothBrowser`) is the macOS Xcode container.
- Follow the global `build-run` skill:
  - **Primary path on macOS**: verify `eyebuild xcode-check FrolothBrowser.xcworkspace`, open `FrolothBrowser.xcworkspace` in Xcode (`xed FrolothBrowser.xcworkspace` or Xcode MCP), and build/test the `FrolothBrowser` shared scheme through Xcode MCP (`BuildProject`, `RunAllTests`, `RunSomeTests`). Always use the `FrolothBrowser` composite scheme so `froloth-browser`, `froloth-browserd`, and `ab-fake-browser` stay synchronized in `BUILT_PRODUCTS_DIR`.
  - **Local CLI fallback** (when Xcode MCP is unavailable, inside isolated worktrees, or for Linux-parity SwiftPM checks): run `eyebuild xcodebuild <purpose> -- -workspace FrolothBrowser.xcworkspace -scheme FrolothBrowser -destination 'platform=macOS' test` or `TMPDIR="$(eyebuild dir tmp)" eyebuild swift <purpose> -- test` so build artifacts stay in `eyebuild`-managed directories instead of creating `.build/` or `Build/` inside the repository. For agent-created worktrees built via Xcode MCP, run `eyebuild xcode-pin FrolothBrowser.xcworkspace` first.
  - Remove temporary `eyebuild` purpose directories with `eyebuild rm <purpose>` when finished.

## Language & Security Hygiene

- Write repository documentation, specs, commit messages, and agent handoffs/reports in English.
- Communicate with the user in Korean.
- Never commit secrets, tokens, cookies, session dumps, personal emails, or user-home absolute paths.
- Report unverified assumptions and any failed checks verbatim; never claim a build or test passed without running it.
