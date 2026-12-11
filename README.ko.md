# BrowserHub

macOS에서 AI 에이전트가 데스크톱 브라우저를 다루는 도구입니다. 세 가지 엔진으로 사용자의 브라우저에서 웹 페이지를 읽고 조작하며, CLI(`browserctl`)와 MCP 서버(`browserctl mcp`)로 제공합니다.

| 엔진 | 브라우저 | 할 수 있는 일 |
| --- | --- | --- |
| `apple_events` | 사용자의 Chrome, 다른 Chromium 브라우저, Safari(로그인 유지) | 탭, 번호 붙은 페이지 요소, 클릭, 입력, JavaScript, 콘솔, 읽을 수 있는 쿠키, 창 스크린숏 |
| `extension` | BrowserHub Chrome 확장을 설치한 사용자의 Chrome | 실제 마우스·키 입력, `await` JavaScript, 네트워크 요청과 응답 본문, 모든 쿠키 |
| `devtools` | BrowserHub가 띄우는 별도 프로필의 Chrome | 위 기능 전부(사용자 로그인 제외)와 `quit` |

> **상태: 이전 작업 중.** 브라우저 엔진을 [mac-pilot](https://github.com/Froloth/mac-pilot)(`mac-cu`)의 `browser` 도구에서 이곳으로 옮기고 있습니다. Xcode 시뮬레이터와 Apple 기기 자동화를 [GestureHub](https://github.com/Froloth/GestureHub)로 옮긴 것과 같은 방식입니다. BrowserHub 1.0.0이 나오기 전까지는 mac-cu의 `browser` 도구를 사용하세요. 계획과 진행 상황은 [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md)에 있습니다.

## 요구 사항

- macOS 26 이상, 빌드에는 Xcode
- 서드파티 라이브러리 없음: Swift, 표준 라이브러리, Apple 프레임워크만 사용

## 라이선스

GNU General Public License v3.0 — [LICENSE](LICENSE)를 참고하세요. mac-pilot에서 옮긴 코드의 저작자 표시는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.
