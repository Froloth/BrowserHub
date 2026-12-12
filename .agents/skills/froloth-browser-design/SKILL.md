---
name: froloth-browser-design
description: Apply the locked FrolothBrowser TUI (조판 리딩 데스크 · Warm Graphite Amber) design environment tokens, anti-slop guardrails, and platform contracts when building or modifying UI and 3D scenes in this repository (the `browserctl tui` terminal browser).
---

# FrolothBrowser TUI Design Environment Skill

Use this project-specific design environment for every UI or 3D change in **FrolothBrowser TUI** (the `browserctl tui` terminal browser, `Sources/ABTUI`). The design project lives in `docs/automated-chrome/tui-design/`.

## Locked Identity
- **Direction**: 조판 리딩 데스크 · Warm Graphite Amber (`editorial-amber`)
- **Metaphor**: 인쇄 교정 데스크 + 웜 그라파이트 앰버 계측 단말
- **Key Accent**: `#9A6000` (Light) / `#E5A024` (Dark)
- **Source of Truth**: `docs/automated-chrome/tui-design/.design-env/tokens.json` + `docs/automated-chrome/tui-design/DESIGN.md`

## Platform Consumption Rules
- **Web**: Import `docs/automated-chrome/tui-design/.design-env/generated/web/tokens.css` (and `tailwind-theme.css` when using Tailwind v4). Never hardcode hex values or `transition: all`.
- **Apple Native**: Use `DesignTokens.Colors`, `DesignTokens.Typography` (Dynamic Type), `DesignTokens.Spacing`, and `DesignTokens.Motion.standard(reduceMotion:)`. Load colors from `docs/automated-chrome/tui-design/.design-env/generated/apple/Assets.xcassets`. Never hardcode `Color(hex:)`, `.font(.system(size:))`, or magic fixed `.frame(width:height:)`.

## Explicitly Rejected Patterns
- Avoid generic AI SaaS clichés (purple hero gradients, unrequested cream/terracotta combos, decorative 01/02/03 badges).

## Mandatory Verification Before Finishing UI/3D Changes
1. Run `design-workbench sync-check --project docs/automated-chrome/tui-design` to verify its `DESIGN.md` matches `docs/automated-chrome/tui-design/.design-env/tokens.json`.
2. Run `design-workbench lint --project docs/automated-chrome/tui-design` and resolve all hard-blocking errors.
3. If a legitimate exception is required, record `{ "ruleId", "path", "reason" }` in `docs/automated-chrome/tui-design/.design-env/allowlist.json` and prune unused entries.
