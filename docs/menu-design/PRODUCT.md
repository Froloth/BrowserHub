# BrowserHub 메뉴 막대 — Product Specification

> Compiled by `design-workbench` on 2026-12-12T14:37:04.950Z.

## 30-Second Value Proposition
메뉴 막대에서 세션 수와 대기 건수를 보고 Chrome 연결 문제를 해결한다.

## Target Audience & Platforms
- **Audience**: macOS에서 BrowserHub를 사용하는 사람
- **Platforms**: apple, web
- **Slug**: `browserhub-menu`

## Everyday Feel References
- macOS 제어 센터
- BrowserHub 0.2.1

## Non-Negotiable Product Constraints
- 한 화면에서 요약하고 필요할 때 펼치기
- 실행 중인 작업은 대기 건수에서 제외
- 연결 문제 옆에 해결 동작 표시

## Real Domain Copy & Stress Cases
- **Primary Action**: 설치 파일 보기
- **Secondary Action**: 확장 프로그램 설정…
- **Navigation**: Chrome 확장 프로그램 · 연결된 세션 · 쓰기 대기열 · Apple 이벤트 권한
- **Long String Stress Test**: `압축해제된 확장 프로그램 로드를 누르고 터미널에 표시된 폴더를 선택하세요. 이미 설치했다면 확장 프로그램을 새로고침하세요.`
- **Empty State**: 연결된 세션 · 0 — 대기 중인 작업 없음
- **Error State**: 다른 설치본에 연결됨 — 아래 폴더에서 install-extension.command를 실행해 이 앱을 Chrome 호스트로 등록하세요.
