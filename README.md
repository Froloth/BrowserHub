# agent-browser

A Swift-based, complete CLI/terminal agentic browser built for both autonomous AI agents and human terminal workflows.

## Status

**Phase 1, milestone M1.1 — pure core.**

The CLI starts a daemon, the daemon launches headless Chrome over the DevTools pipe, and sessions can be
opened, listed and closed. The snapshot core (accessibility-tree normalizer, element refs, text and JSON
renderers) is implemented and tested without a browser. Page commands (`open`, `snapshot`, `click`, …)
are not implemented yet.

```bash
eyebuild swift dev -- build
eyebuild swift dev -- test
"$(eyebuild swift dev -- build --show-bin-path | tail -1)/agent-browser" session open --json
```

## Documents

- [docs/VISION.md](docs/VISION.md) — Goals and requirements
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Approved architecture, milestones and measurements
- [docs/adr/](docs/adr/) — Decision records
- [AGENTS.md](AGENTS.md) — Engineering and build/test working rules
