# ADR 0008: Distribution and binary name

- Status: Accepted (2026-12-07). Owner confirmed `FrolothBrowser` (`froloth-browser` and `froloth-browserd`) under
  `github.com/Froloth/FrolothBrowser`.

## Context

The product is two executables that must sit in one directory: the CLI starts the companion daemon from its
own directory and never searches `PATH`. The CLI and MCP contract is frozen as
`Tests/Fixtures/schema-v1.json` (`froloth-browser schema` prints it byte for byte).

The earlier working name `agent-browser` was already taken by another project in both large registries
(checked 2026-12-07):

| Registry | Entry | Owner | Version | Installed executable |
| --- | --- | --- | --- | --- |
| npm | `agent-browser`, created 2026-01-11 | `vercel-labs/agent-browser` | 0.45.0 | `agent-browser` |
| Homebrew core | formula `agent-browser` | same project (`agent-browser.dev`) | 0.45.0 | `agent-browser` |

Both describe themselves as a "Browser automation CLI for AI agents", the same space as this project.

Collision analysis:

- `PATH`: a user with the npm or Homebrew package gets whichever `agent-browser` comes first. Scripts and
  MCP client configurations that name the bare command can run the wrong tool. Its flags and JSON differ,
  so failures would be confusing rather than obvious.
- Homebrew: a personal tap formula named `agent-browser` conflicts with the core formula of the same name,
  and both link the same file into the Homebrew prefix.
- npm: the package name is taken, and a scoped package (`@<scope>/agent-browser`) would still install an
  `agent-browser` executable.
- Searches: documentation and issue reports for the two tools would mix.

## Decision

1. Ship the project under `Froloth/FrolothBrowser` with package name `FrolothBrowser` and executables
   `froloth-browser` and `froloth-browserd`, aligning with the `Froloth` organization naming convention.
2. Rename the environment prefix and default state directory in `0.1.0` to `FROLOTH_BROWSER_*` and
   `~/Library/Application Support/froloth-browser` (`~/.local/state/froloth-browser` on Linux), keeping the
   JSON wire/schema contract unchanged (`schemaVersion: 1`, since `schema-v1.json` names commands, not the
   binary name).
3. Distribute a versioned tarball through GitHub Releases (`v0.1.0`). `scripts/package-release.sh` builds
   release binaries through `eyebuild` (outside the repository) and writes
   `froloth-browser-<version>-<os>-<arch>.tar.gz` containing `froloth-browser`, `froloth-browserd`,
   `README.md`, and `schema-v1.json`, plus a `.sha256` manifest covering the archive and each file in it.
   The script refuses to pack a binary whose `schema` output differs from the frozen fixture.
4. Homebrew: distribute through a Froloth tap formula (`froloth-browser`) built from source or verified release
   tarball without colliding with Homebrew core's `agent-browser`.
5. Signing on macOS: SwiftPM release builds on Apple silicon carry an ad-hoc linker signature. Before wide
   Gatekeeper distribution outside local installs, sign both executables with a Developer ID Application
   certificate and hardened runtime, then notarize a zip with `notarytool`.
6. Linux: the same script produces a `linux-<arch>` tarball once Linux CI exists (see the architecture
   document). No signing.

## Consequences

- Early macOS users can install `0.1.0` directly into `~/.local/bin` or from the signed/checksummed GitHub
  Release tarball with zero `PATH` or Homebrew collision.
- No compatibility shim for the legacy `agent-browser` / `AGENT_BROWSER_*` names is needed before `0.1.0`.
- Notarization requires Apple Developer credentials and remains optional for developer/ad-hoc local builds.
