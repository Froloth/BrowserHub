# AGENTS.md

- BrowserHub MUST NOT depend on third-party libraries, including libraries copied into the repository. Use Swift, the standard library and frameworks supplied by macOS or Xcode.
- Scope: desktop browser automation only (Chrome, other Chromium browsers, Safari on the Mac). Mac desktop app automation stays in `Froloth/mac-pilot` (`mac-cu`); Xcode Simulator and physical Apple device work stays in `Froloth/GestureHub`.
- Follow [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md) until 1.0.0. Work one PR at a time in the stated order; check each box only with the evidence the plan names. A PR that changes a user interaction waits for the owner's review before merge.
- Keep the `browser` tool contract of mac-cu 2.3.0 (actions, engines, arguments, refusal rules) unless the plan records a change. Covered clicks are refused before dispatch; the `devtools` engine uses only an owned loopback port and profile.
- Do not include credentials, cookies, tokens, browser profiles, generated executables or local evidence in Git or release archives. Do not show cookie values or tokens beyond what a task needs.
- Keep code moved from mac-pilot attributed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Before launching a native app or helper in a check, use a parent watchdog with a deadline, an exact process budget and cleanup on failure. Run foreground desktop checks serially on an unlocked desktop.
- Commit, push and publish only within the owner's authorized scope.
