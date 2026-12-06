# agent-browser

A Swift-based, complete CLI/terminal agentic browser built for both autonomous AI agents and human terminal workflows.

## Status

**Phase 1 complete (M1.0–M1.4) — headless agentic CLI.**

The CLI auto-starts `agent-browserd`, launches headless Chrome over the DevTools pipe, and manages
isolated ephemeral sessions or persistent named profiles (`session open --profile work`). A starting
daemon runs its crash janitor against leftover browsers before listening, and each session serializes page
commands through a per-session FIFO queue. Multi-frame accessibility snapshots (spanning open/closed shadow
roots and cross-site frames) assign `@eN`/`@fN` refs, power all 13 Phase 1 page commands (`open`,
`snapshot`, `click`, `fill`, `type`, `press`, `wait`, `eval`, `screenshot`, `get`, `back`, `forward`,
`reload`), and redact or block password values in snapshots and `get` (`eval` runs unrestricted page
JavaScript; CLI `fill` takes argv until Phase 2 `--secret-stdin`/`--secret-env`).

```bash
eyebuild swift dev -- build
eyebuild swift dev -- test

AB="$(eyebuild swift dev -- build --show-bin-path | tail -1)/agent-browser"
"$AB" open https://example.test/login
"$AB" snapshot
"$AB" fill @e1 agent@example.test
"$AB" click @e4 --snapshot
"$AB" get url
"$AB" screenshot --output page.png
"$AB" daemon stop
```

## Documents

- [docs/VISION.md](docs/VISION.md) — Goals and requirements
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Approved architecture, milestones and measurements
- [docs/adr/](docs/adr/) — Decision records
- [AGENTS.md](AGENTS.md) — Engineering and build/test working rules
