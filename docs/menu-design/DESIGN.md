# BrowserHub 메뉴 막대 — Design Environment

## Chosen Direction: A · 한눈에 보기 (`summary`)
- **Tagline**: 세션과 대기 건수를 나란히 보고, 연결 문제 바로 아래에서 해결합니다.
- **Reference Metaphor**: macOS 제어 센터
- **Rationale**: 평소에는 짧고, 연결 문제가 생기면 같은 자리에서 필요한 안내만 펼칩니다.

## Structural Layout Profile
- **Navigation**: `inline-switcher`
- **Surface Treatment**: `inset-grouped`
- **Content Layout**: `bento-metrics`
- **Viewport Focus**: `metrics-dashboard`
## Plain-Language Dial Summary
- **Density**: 40/100
- **Warmth**: 43/100
- **Border Clarity**: 30/100
- **Roundness**: 66/100
- **Motion**: 22/100

## Owner Co-Design Notes
A · 한눈에 보기. 세션 수와 대기 건수를 첫 줄에 배치하고 연결 문제의 해결 방법을 바로 표시합니다.

## Explicitly Rejected Patterns
- `불필요한 클릭`

## Generated Platform Artifacts
- SwiftUI Tokens: `.design-env/generated/apple/DesignTokens.swift`
- Xcode Color Sets: `.design-env/generated/apple/Assets.xcassets/`

## Locked Design Tokens

<!-- design-workbench:tokens:start -->
> Single Source of Truth synced from `.design-env/tokens.json`.

### Semantic Color Tokens

| Token | Light | Dark | High-Contrast Light | High-Contrast Dark |
| --- | --- | --- | --- | --- |
| `color.canvas` | `#E9EDF2` | `#151718` | `#FFFFFF` | `#050608` |
| `color.surface` | `#F5F7F9` | `#1D2022` | `#F5F6F8` | `#0E1014` |
| `color.surfaceElevated` | `#FFFFFF` | `#262A2D` | `#FFFFFF` | `#181C22` |
| `color.textPrimary` | `#17191A` | `#F1F3F2` | `#0A0A0B` | `#FFFFFF` |
| `color.textSecondary` | `#545B61` | `#9BA3A9` | `#272A30` | `#E2E6EC` |
| `color.border` | `#CDD1D0` | `#353A3E` | `#4A4F59` | `#8E96A4` |
| `color.borderStrong` | `#858D86` | `#656D73` | `#0A0A0B` | `#FFFFFF` |
| `color.accent` | `#0062C8` | `#70BCFF` | `#004A98` | `#92CCFF` |
| `color.accentForeground` | `#FFFFFF` | `#111213` | `#FFFFFF` | `#050608` |
| `color.danger` | `#B91C1C` | `#F87171` | `#991B1B` | `#FF6B6B` |
| `color.success` | `#1F7A4C` | `#4ADE80` | `#14532D` | `#4ADE80` |
| `color.warning` | `#A16207` | `#FBBF24` | `#854D0E` | `#FACC15` |

### Typography, Spacing, Radius & Motion

| Category | Token | Value |
| --- | --- | --- |
| Typography | `displayFont` | `-apple-system` |
| Typography | `bodyFont` | `-apple-system` |
| Typography | `monoFont` | `SF Mono` |
| Typography | `appleDesign` | `rounded` |
| Typography | `size.body / title / display` | `14px / 20px / 24px` |
| Spacing | `xs / sm / md / lg / xl / panelPadding` | `4px / 9px / 15px / 21px / 30px / 19px` |
| Radius | `sm / md / lg / pill` | `5px / 9px / 15px / 999px` |
| Border | `width / strongWidth / focusRingWidth` | `1px / 1.5px / 2px` |
| Motion | `durationFast / Base / Slow` | `90ms / 155ms / 253ms` |
| Motion | `easing / spring` | `cubic-bezier(0.2, 0, 0, 1)` (response `0.24`, damping `0.89`) |
| Motion | `reducedMotionPolicy` | `respect-system-instant-fade` |
<!-- design-workbench:tokens:end -->

## Verification Commands
- Drift check: `design-workbench sync-check --project .`
- Deterministic lint: `design-workbench lint --project .`
