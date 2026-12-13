# AGENTS.md

- BrowserHub MUST NOT depend on third-party libraries, including libraries copied into the repository. Use Swift, the standard library and frameworks supplied by macOS or Xcode.
- Scope: desktop browser automation only (Chrome, other Chromium browsers, Safari on the Mac). Mac desktop app automation stays in `Froloth/mac-pilot` (`mac-cu`); Xcode Simulator and physical Apple device work stays in `Froloth/GestureHub`.
- Use the [project glossary](docs/GLOSSARY.md) for terminology. Keep the four current `engine` values separate from the two target backends. The [agent browser plan](docs/AGENT_BROWSER_PLAN.md) describes proposed work. Record verified coverage in the [capability ledger](docs/CAPABILITY_LEDGER.md).
- Follow [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md) until 1.0.0. Work one PR at a time in the stated order; check each box only with the evidence the plan names. A PR that changes a user interaction waits for the owner's review before merge.
- Core rule, above feature parity: websites must not be able to tell that an AI or automation is operating the browser. Input only through trusted events (CDP `Input.*` or macOS input events), nothing left in the page's main world (no globals, wrapped functions or DOM attributes), no automation-only signals (`navigator.webdriver`, `--enable-automation`, `Runtime.enable` traces). Never solve or bypass CAPTCHAs or human checks (hand them to the user), never spoof another person's or device's fingerprint, mass-create accounts or evade rate limits. Every engine PR reports `Tests/Fixtures/signals.html` results; any automation signal fails it. Details: [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md#핵심-원칙-웹사이트가-ai자동화로-의심하지-않는다).
- Keep the `browser` tool contract of mac-cu 2.3.0 (actions, engines, arguments, refusal rules) unless the plan records a change. Where it conflicts with the core rule, the core rule wins. Covered clicks are refused before dispatch; the `devtools` engine uses only an owned loopback port and profile.
- Do not include credentials, cookies, tokens, browser profiles, generated executables or local evidence in Git or release archives. Do not show cookie values or tokens beyond what a task needs.
- Keep code moved from mac-pilot attributed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Before launching a native app or helper in a check, use a parent watchdog with a deadline, an exact process budget and cleanup on failure. Run foreground desktop checks serially on an unlocked desktop.
- Commit, push and publish only within the owner's authorized scope.

## Automated Chrome engine

These rules apply to the automated Chrome commands of `browserctl` that came from FrolothBrowser: the `AB*`, `AutomatedChromeCLI` and `ab-fake-browser` targets, `HubDaemon`, and their tests. Scope and architecture: [docs/automated-chrome/VISION.md](docs/automated-chrome/VISION.md) and [docs/automated-chrome/ARCHITECTURE.md](docs/automated-chrome/ARCHITECTURE.md).

- Target Swift 6 language mode with strict concurrency and zero compiler warnings. Write unit and integration tests with `swift-testing`.
- Keep core state machines, protocol codecs, snapshot normalizers and action planners as pure value types; push browser-engine, terminal, filesystem and process I/O to explicit boundary modules.
- Validate all external inputs (URLs, selectors, IPC frames, cookies, filesystem paths) at boundaries using typed errors.
- Avoid speculative abstractions or premature wrappers.
- The root `Package.swift` is the single source of truth for these targets, their dependencies and their Swift 6 `strict` flags.
- Build and test from the repository root with the global `build-run` skill: `TMPDIR="$(eyebuild dir tmp)" eyebuild swift <purpose> -- test`, so build artifacts stay in `eyebuild`-managed directories instead of `.build/` inside the repository. Remove temporary purpose directories with `eyebuild rm <purpose>` when finished.
- Strict lint runs from the repository root: `swiftlint lint --strict --quiet`. The root [.swiftlint.yml](.swiftlint.yml) sets the linted folders; only `BrowserKit`, `browserctl` and `BrowserKitTests` (Swift 5 mode) are excluded, and `SwiftLintTests` fails when the linted file count differs from the Swift files of the other folders.
- Write repository documentation, specs, commit messages and agent handoffs or reports in English. Communicate with the user in Korean.
- Report unverified assumptions and any failed checks verbatim; never claim a build or test passed without running it.
