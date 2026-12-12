# BrowserHub

macOS에서 AI 에이전트가 데스크톱 브라우저를 다루는 도구입니다. 세 가지 엔진으로 사용자의 브라우저에서 웹 페이지를 읽고 조작하며, CLI(`browserctl`)와 MCP 서버(`browserctl mcp`)로 제공합니다.

| 엔진 | 브라우저 | 할 수 있는 일 |
| --- | --- | --- |
| `apple_events` | 사용자의 Chrome, 다른 Chromium 브라우저, Safari(로그인 유지) | 탭, 번호 붙은 페이지 요소, 클릭, 입력, JavaScript, 콘솔, 읽을 수 있는 쿠키, 창 스크린숏 |
| `extension` | BrowserHub Chrome 확장을 설치한 사용자의 Chrome | 실제 마우스·키 입력, `await` JavaScript, 네트워크 요청과 응답 본문, 모든 쿠키 |
| `devtools` | BrowserHub가 띄우는 별도 프로필의 Chrome | 위 기능 전부(사용자 로그인 제외)와 `quit` |

> **상태: 이전 작업 중.** 브라우저 엔진을 [mac-pilot](https://github.com/Froloth/mac-pilot)(`mac-cu`)의 `browser` 도구에서 이곳으로 옮기고 있습니다. Xcode 시뮬레이터와 Apple 기기 자동화를 [GestureHub](https://github.com/Froloth/GestureHub)로 옮긴 것과 같은 방식입니다. BrowserHub 1.0.0이 나오기 전까지는 mac-cu의 `browser` 도구를 사용하세요. 계획과 진행 상황은 [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md)에 있습니다.

## devtools 엔진 써 보기

지금 BrowserHub에는 `devtools` 엔진만 있습니다. 디버깅용입니다. 별도 Chrome 프로필을 loopback 디버깅 포트로 띄우므로 페이지가 알아챌 수 있습니다(`navigator.webdriver`가 `true`).

```sh
swift build
.build/debug/browserctl --engine devtools open https://example.org
.build/debug/browserctl --engine devtools page
.build/debug/browserctl --engine devtools click 0
.build/debug/browserctl --engine devtools quit
```

페이지 스크립트는 격리된 월드에서만 실행하고 입력은 CDP `Input.*`으로만 보내므로 페이지에 흔적을 남기지 않습니다. `console`과 `verify`는 쓸 수 없고, `js`는 격리된 월드에서 실행되며(DOM만 보이고 페이지 변수는 보이지 않음), `fill`은 선택 메뉴의 항목을 고르지 않습니다. 액션 목록은 `browserctl --help`에 있습니다.

MCP 서버로 쓰기(도구는 `browser` 하나, 인자는 mac-cu `browser` 도구와 같음):

```sh
claude mcp add browserhub -- "$PWD/.build/debug/browserctl" mcp
```

모든 세션과 `browserctl` 실행은 필요할 때 시작되는 BrowserHub 데몬 하나를 거칩니다. 데몬이 Chrome을 소유하고, 한 엔진의 쓰기 액션은 한 번에 한 세션만 실행합니다. 나머지 세션은 기다리고(`wait`, 기본 15초), 엔진을 쥔 세션의 결과에는 기다리는 세션이 표시됩니다(`coordination.waiting`). `browserctl status`가 보유자와 대기열을 보여 줍니다.

## FrolothBrowser (통합 중)

`froloth-browser/`에는 [FrolothBrowser](https://github.com/Froloth/FrolothBrowser)가 git 기록과 함께 들어 있습니다. 자체 headless Chrome을 다루는 CLI, MCP 서버, 터미널 브라우저입니다. 루트 패키지가 이 타깃들을 빌드하고, BH-7.3부터 `browserctl daemon`이 이것도 맡습니다. `froloth-browser`는 같은 데몬을 띄우고 그 데몬과 통신하며, 쓰기 명령은 같은 FIFO 대기열(엔진 `automated_chrome`)에서 차례를 기다립니다. [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md)의 BH-7이 명령을 단계별로 `browserctl`로 옮깁니다. 위 규칙의 밝힌 예외가 하나 남아 있습니다. 사이트는 이 Chrome이 자동화됐다는 것을 알 수 있습니다(`navigator.webdriver`, `HeadlessChrome`). Apple의 SwiftNIO와 Swift Argument Parser에 의존합니다([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 참고).

## 요구 사항

- macOS 26 이상, 빌드에는 Xcode
- BrowserKit에는 서드파티 라이브러리가 없습니다. Swift, 표준 라이브러리, Apple 프레임워크만 사용합니다. BH-7.3부터 `browserctl`은 합친 데몬을 거쳐 Apple의 SwiftNIO도 링크합니다. 소유자가 Apple Swift 패키지를 허용했고, BH-7.6의 범위는 다시 정합니다.

## 라이선스

GNU General Public License v3.0 — [LICENSE](LICENSE)를 참고하세요. mac-pilot에서 옮긴 코드의 저작자 표시는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.
