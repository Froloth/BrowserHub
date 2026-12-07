# ADR 0008: Distribution and binary name

- Status: Proposed (2026-12-07). The binary name needs an owner decision before any package-manager
  release.

## Context

The product is two executables that must sit in one directory: the `agent-browser` CLI starts the
`agent-browserd` daemon from its own directory and never searches `PATH`. The CLI and MCP contract is
frozen as `Tests/Fixtures/schema-v1.json` (`agent-browser schema` prints it byte for byte).

The name `agent-browser` is already taken by another project in both large registries (checked
2026-12-07):

| Registry | Entry | Owner | Version | Installed executable |
| --- | --- | --- | --- | --- |
| npm | `agent-browser`, created 2026-01-11 | `vercel-labs/agent-browser` | 0.45.0 | `agent-browser` |
| Homebrew core | formula `agent-browser` | same project (`agent-browser.dev`) | 0.45.0 | `agent-browser` |

Both describe themselves as a "Browser automation CLI for AI agents", the same space as this project.

Collision analysis:

- `PATH`: a user with the npm or Homebrew package gets whichever `agent-browser` comes first. Scripts and
  MCP client configurations that name the bare command can run the wrong tool. Its flags and JSON differ,
  so failures would be confusing rather than obvious.
- Homebrew: a formula in a personal tap named `agent-browser` conflicts with the core formula of the same
  name, and both link the same file into the Homebrew prefix. A rename in a tap does not fix the
  executable name.
- npm: the package name is taken. A scoped package (`@<scope>/agent-browser`) is possible, but its
  `bin` entry would still install an `agent-browser` executable and collide.
- Searches: documentation and issue reports for the two tools would mix.

Names checked as free on 2026-12-07 (npm `E404` and no Homebrew formula): `abrowser`,
`ab-browser`, `swift-agent-browser`, `agent-browser-swift`. Free today does not mean free at release time.

## Decision

1. Distribute a versioned tarball first. `scripts/package-release.sh` builds release binaries through
   `eyebuild` (outside the repository) and writes `agent-browser-<version>-<os>-<arch>.tar.gz` with
   `agent-browser`, `agent-browserd`, `README.md`, and `schema-v1.json`, plus a `.sha256` manifest that
   covers the archive and each file in it. The script refuses to pack a binary whose `schema` output
   differs from the frozen fixture.
2. Do not publish to npm or Homebrew under the name `agent-browser`.
3. Before the first package-manager release, rename the shipped executables to one free name and its
   daemon (for example `abrowser` and `abrowserd`). The owner picks the name. The rename changes only the
   executable names, the help text, and the documentation: the schema contains command names, not
   the binary name, so `schemaVersion` stays 1. The `AGENT_BROWSER_*` environment variables and the home
   directory keep their names for compatibility, or move with a documented fallback.
4. Homebrew: ship through a personal tap (`brew install <owner>/tap/<name>`) built from the release
   tarball. Apply to Homebrew core only after the name and the release cadence are stable.
5. Signing on macOS: SwiftPM release builds on Apple silicon carry only an ad-hoc linker signature.
   Before public binaries are offered, sign both executables with a Developer ID Application
   certificate and the hardened runtime, then notarize a zip of them with `notarytool`. A bare
   executable cannot be stapled, so first launch needs Gatekeeper to reach Apple online. A Homebrew
   formula that builds from source needs none of this.
6. Linux: the same script produces a `linux-<arch>` tarball once Linux CI exists (see the architecture
   document). No signing.

## Consequences

- Early users can install today from a tarball with a checksum, with no name conflict as long as they
  place the files in their own directory.
- The rename is cheap now and expensive after users write scripts and MCP configurations; it should
  happen before the first public release.
- Notarization needs an Apple Developer account and adds a release step that cannot run in CI without
  stored credentials. Until then, releases are for developers who accept an ad-hoc-signed binary.
