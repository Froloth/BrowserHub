# FrolothBrowser TUI — Design Environment

## Chosen Direction: 조판 리딩 데스크 · Warm Graphite Amber (`editorial-amber`)
- **Tagline**: 본문 72열 최적 조판 폭과 절제된 스프루스 신호의 독서 중심 워크벤치
- **Reference Metaphor**: 인쇄 교정 데스크 + Neovim Zen 리딩 모드
- **Rationale**: 정보 밀도를 한 단계 낮춰 본문 단락과 고정 슬롯 이미지가 호흡할 여백을 확보합니다. 기사·위키·RFC 문서를 읽는 시간이 가장 긴 사용자에게 맞춘 대비안입니다.

## Plain-Language Dial Summary
- **Density**: 46/100
- **Warmth**: 38/100
- **Border Clarity**: 50/100
- **Roundness**: 16/100
- **Motion**: 18/100

## Owner Co-Design Notes
색상은 웜 그라파이트 바탕 + 앰버 신호

## Explicitly Rejected Patterns
- None explicitly tagged

## Generated Platform Artifacts
- Web CSS: `.design-env/generated/web/tokens.css`
- Tailwind v4 `@theme`: `.design-env/generated/web/tailwind-theme.css`
- SwiftUI Tokens: `.design-env/generated/apple/DesignTokens.swift`
- Xcode Color Sets: `.design-env/generated/apple/Assets.xcassets/`

## Locked Design Tokens

<!-- design-workbench:tokens:start -->
> Single Source of Truth synced from `.design-env/tokens.json`.

### Semantic Color Tokens

| Token | Light | Dark | High-Contrast Light | High-Contrast Dark |
| --- | --- | --- | --- | --- |
| `color.canvas` | `#EFECE6` | `#131210` | `#FFFFFF` | `#050608` |
| `color.surface` | `#F8F6F1` | `#1B1916` | `#F5F6F8` | `#0E1014` |
| `color.surfaceElevated` | `#FFFFFF` | `#24211D` | `#FFFFFF` | `#181C22` |
| `color.textPrimary` | `#1B1916` | `#ECE6DA` | `#0A0A0B` | `#FFFFFF` |
| `color.textSecondary` | `#5E574D` | `#9A9184` | `#272A30` | `#E2E6EC` |
| `color.border` | `#C3BDB3` | `#3B362F` | `#4A4F59` | `#8E96A4` |
| `color.borderStrong` | `#807769` | `#6C6559` | `#0A0A0B` | `#FFFFFF` |
| `color.accent` | `#9A6000` | `#E5A024` | `#754900` | `#EBB759` |
| `color.accentForeground` | `#FFFFFF` | `#171207` | `#FFFFFF` | `#050608` |
| `color.danger` | `#B42318` | `#F87171` | `#991B1B` | `#FF6B6B` |
| `color.success` | `#246B43` | `#52C97D` | `#14532D` | `#4ADE80` |
| `color.warning` | `#9A6000` | `#E5A024` | `#854D0E` | `#FACC15` |

### Typography, Spacing, Radius & Motion

| Category | Token | Value |
| --- | --- | --- |
| Typography | `displayFont` | `'Pretendard Variable', -apple-system, BlinkMacSystemFont, sans-serif` |
| Typography | `bodyFont` | `'Pretendard Variable', -apple-system, BlinkMacSystemFont, sans-serif` |
| Typography | `monoFont` | `'SF Mono', 'JetBrains Mono', ui-monospace, Menlo, monospace` |
| Typography | `appleDesign` | `default` |
| Typography | `size.body / title / display` | `14px / 20px / 24px` |
| Spacing | `xs / sm / md / lg / xl / panelPadding` | `4px / 8px / 15px / 21px / 29px / 19px` |
| Radius | `sm / md / lg / pill` | `1px / 2px / 4px / 999px` |
| Border | `width / strongWidth / focusRingWidth` | `1px / 2px / 2px` |
| Motion | `durationFast / Base / Slow` | `86ms / 149ms / 243ms` |
| Motion | `easing / spring` | `cubic-bezier(0.2, 0, 0, 1)` (response `0.23`, damping `0.9`) |
| Motion | `reducedMotionPolicy` | `respect-system-instant-fade` |
<!-- design-workbench:tokens:end -->

## Verification Commands
- Drift check: `design-workbench sync-check --project .`
- Deterministic lint: `design-workbench lint --project .`
