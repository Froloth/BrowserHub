# Automated Chrome Engine Working Rules

This folder holds the automated Chrome commands of `browserctl` (imported from FrolothBrowser; the
`froloth-browser` executable was removed in BH-7.4b): a Swift-based, full-featured CLI/terminal agentic browser. See `docs/VISION.md` for scope and architectural axes.

## Engineering Standards

- Target Swift 6 language mode with strict concurrency and zero compiler warnings.
- Write unit and integration tests with `swift-testing`.
- Keep core state machines, protocol codecs, snapshot normalizers, and action planners as pure value types; push browser-engine, terminal, filesystem, and process I/O to explicit boundary modules.
- Validate all external inputs (URLs, selectors, IPC frames, cookies, filesystem paths) at boundaries using typed errors.
- Avoid speculative abstractions or premature wrappers until the architecture plan is approved.

## Build & Test Workflow

- Since BH-7.3 the BrowserHub root `Package.swift` is the single source of truth for these targets, their dependencies, and their Swift 6 `strict` flags. There is no nested package, no Xcode workspace, and no Linux build any more.
- Follow the global `build-run` skill:
  - Build and test from the repository root: `TMPDIR="$(eyebuild dir tmp)" eyebuild swift <purpose> -- test` so build artifacts stay in `eyebuild`-managed directories instead of creating `.build/` inside the repository. `browserctl` (the commands and the daemon) and `ab-fake-browser` land in the same products directory.
  - Remove temporary `eyebuild` purpose directories with `eyebuild rm <purpose>` when finished.

## Language & Security Hygiene

- Write repository documentation, specs, commit messages, and agent handoffs/reports in English.
- Communicate with the user in Korean.
- Never commit secrets, tokens, cookies, session dumps, personal emails, or user-home absolute paths.
- Report unverified assumptions and any failed checks verbatim; never claim a build or test passed without running it.
