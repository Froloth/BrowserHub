# ADR 0005: Use the installed browser first

- Status: Provisional (2026-12-05). Adopted as the default; not yet confirmed by the owner.

## Context

The browser binary can be the one already installed, or a pinned build that the tool downloads and
manages. A managed download gives reproducible tests but adds a downloader, integrity checks and storage
management to Phase 1.

## Decision

Phase 1 uses an installed browser: explicit path, then `FROLOTH_BROWSER_CHROME`, then system locations.
Phase 2 adds `froloth-browser install`, which downloads a pinned Chrome for Testing and takes precedence.

## Consequences

- No setup step on a machine that has Chrome.
- An auto-updating system Chrome can change accessibility-tree details between runs. Tests record the
  browser version, and golden snapshots are pinned to Chrome for Testing once `install` exists.
- The lookup order is a few lines of pure code and is cheap to change if this decision is reversed.
- On macOS the installed Chrome needs a logged-in desktop session even in headless mode (measured with
  Chrome 159). Hosts without one need another binary; `chrome-headless-shell` is the candidate and is not
  measured yet.
