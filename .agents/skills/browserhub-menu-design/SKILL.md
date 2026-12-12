---
name: browserhub-menu-design
description: Apply the locked BrowserHub 메뉴 막대 (A · 한눈에 보기) design environment tokens, anti-slop guardrails, and platform contracts when building or modifying UI and 3D scenes in this repository.
---

# BrowserHub 메뉴 막대 Design Environment Skill

Use this project-specific design environment for every UI or 3D change in **BrowserHub 메뉴 막대**.

## Locked Identity
- **Direction**: A · 한눈에 보기 (`summary`)
- **Metaphor**: macOS 제어 센터
- **Layout Architecture**: `inline-switcher` · `bento-metrics` · `inset-grouped` · `metrics-dashboard`
- **Key Accent**: `#0062C8` (Light) / `#70BCFF` (Dark)
- **Source of Truth**: `docs/menu-design/.design-env/tokens.json` + `docs/menu-design/DESIGN.md`

## Platform Consumption Rules
- **Web**: Import `docs/menu-design/.design-env/generated/web/tokens.css` (and `tailwind-theme.css` when using Tailwind v4). Never hardcode hex values or `transition: all`.
- **Apple Native**: Use `DesignTokens.Colors`, `DesignTokens.Typography` (Dynamic Type), `DesignTokens.Spacing`, and `DesignTokens.Motion.standard(reduceMotion:)`. Load colors from `docs/menu-design/.design-env/generated/apple/Assets.xcassets`. Never hardcode `Color(hex:)`, `.font(.system(size:))`, or magic fixed `.frame(width:height:)`.

## Explicitly Rejected Patterns
- Do NOT introduce `불필요한 클릭`.

## Mandatory Verification Before Finishing UI/3D Changes
1. Run `design-workbench sync-check --project docs/menu-design` to verify `docs/menu-design/DESIGN.md` matches `docs/menu-design/.design-env/tokens.json`.
2. Run `design-workbench lint --project docs/menu-design` and resolve all hard-blocking errors.
3. If a legitimate exception is required, record `{ "ruleId", "path", "reason" }` in `docs/menu-design/.design-env/allowlist.json` and prune unused entries.
