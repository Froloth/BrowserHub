# agent-browser

A Swift-based, complete CLI/terminal agentic browser built for both autonomous AI agents and human terminal workflows.

## Status

**Phase 2 in progress (M2.0–M2.1 complete; Phase 1 M1.0–M1.4 complete) — multi-tab headless agentic CLI.**

The CLI auto-starts `agent-browserd`, launches headless Chrome over the DevTools pipe, and manages
isolated ephemeral sessions or persistent named profiles (`session open --profile work`). A starting
daemon runs its crash janitor against leftover browsers before listening, and each session serializes page
and tab commands through a per-session FIFO queue. Multi-tab management (`tab list`, `tab new`,
`tab switch`, `tab close`, `--tab <id>`, popup `openedTab` reporting) keeps per-tab `@eN`/`@fN` ref tables
and snapshots isolated across shadow roots and cross-site frames while keeping password values redacted or
blocked across snapshots and `get` (`eval` runs unrestricted page JavaScript; CLI `fill` takes argv until
Phase 2 `--secret-stdin`/`--secret-env`).

Targets are `@eN` refs, `css=<selector>`, `text=<text>` (case-insensitive substring; quote it for an
exact match) or `role=<role>[name="…"][exact=false][level=N]`; text and role targets reach into closed
shadow roots and cross-site frames. Snapshots can be cut to a budget: `--mode text` (Markdown),
`--viewport`, `--scope @eN|@fN`, `--depth N`, `--max-tokens N` (4 bytes per token) and `--diff`. Every cut
is counted on a `… N more (use --scope @e7)` line, and a node that was cut gets no ref until a snapshot
delivers it.

```bash
# Xcode workspace (macOS primary; shared scheme builds agent-browser + agent-browserd + tests)
eyebuild xcode-check AgentBrowser.xcworkspace   # confirm build outputs stay under /Volumes/eyedisk
xed AgentBrowser.xcworkspace                   # build/test scheme "AgentBrowser" in Xcode

# Or build/test via CLI under /Volumes/eyedisk/build
eyebuild xcodebuild dev-ws -- -workspace AgentBrowser.xcworkspace -scheme AgentBrowser -destination 'platform=macOS' test
eyebuild swift dev -- build
eyebuild swift dev -- test

AB="$(eyebuild swift dev -- build --show-bin-path | tail -1)/agent-browser"
"$AB" open https://example.test/login
"$AB" snapshot
"$AB" fill @e1 agent@example.test
"$AB" click @e4 --snapshot
"$AB" click 'role=button[name="Continue"]'
"$AB" get count 'text=Reset'
"$AB" snapshot --depth 1 --max-tokens 400
"$AB" snapshot --scope @f1
"$AB" snapshot --viewport --mode text
"$AB" snapshot --diff
"$AB" tab new https://example.test/docs
"$AB" tab list
"$AB" snapshot --tab t1
"$AB" tab switch t1
"$AB" tab close t2
"$AB" screenshot --output page.png
"$AB" daemon stop
```

## Documents

- [docs/VISION.md](docs/VISION.md) — Goals and requirements
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Approved architecture, milestones and measurements
- [docs/adr/](docs/adr/) — Decision records
- [AGENTS.md](AGENTS.md) — Engineering and build/test working rules
