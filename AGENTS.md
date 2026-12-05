# agent-browser Working Rules

`agent-browser` is a Swift-based, full-featured CLI/terminal agentic browser. See `docs/VISION.md` for scope and architectural axes.

## Engineering Standards

- Target Swift 6 language mode with strict concurrency and zero compiler warnings.
- Write unit and integration tests with `swift-testing`.
- Keep core state machines, protocol codecs, snapshot normalizers, and action planners as pure value types; push browser-engine, terminal, filesystem, and process I/O to explicit boundary modules.
- Validate all external inputs (URLs, selectors, IPC frames, cookies, filesystem paths) at boundaries using typed errors.
- Avoid speculative abstractions or premature wrappers until the architecture plan is approved.

## Build & Test Workflow

- Follow the global `build-run` skill: run builds and tests through `eyebuild` (for example, `eyebuild swift agent-browser-test -- test`) so build artifacts stay under `/Volumes/eyedisk/build` instead of creating `.build/` inside the repository.
- Remove temporary `eyebuild` purpose directories with `eyebuild rm <purpose>` when finished.

## Language & Security Hygiene

- Write repository documentation, specs, commit messages, and agent handoffs/reports in English.
- Communicate with the user in Korean.
- Never commit secrets, tokens, cookies, session dumps, personal emails, or user-home absolute paths.
- Report unverified assumptions and any failed checks verbatim; never claim a build or test passed without running it.
