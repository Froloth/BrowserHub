# BrowserHub

macOS에서 AI 에이전트가 데스크톱 브라우저를 다루는 도구입니다. 세 가지 엔진으로 사용자의 브라우저에서 웹 페이지를 읽고 조작하며, CLI(`browserctl`)와 MCP 서버(`browserctl mcp`)로 제공합니다.

| 엔진 | 브라우저 | 할 수 있는 일 |
| --- | --- | --- |
| `apple_events` | 사용자의 Chrome, 다른 Chromium 브라우저, Safari(로그인 유지) | 탭, 번호 붙은 페이지 요소, 클릭, 입력, JavaScript, 콘솔, 읽을 수 있는 쿠키, 창 스크린숏 |
| `extension` | BrowserHub Chrome 확장을 설치한 사용자의 Chrome | 실제 마우스·키 입력, `await` JavaScript, 네트워크 요청과 응답 본문, 모든 쿠키 |
| `devtools` | BrowserHub가 띄우는 별도 프로필의 Chrome | 위 기능 전부(사용자 로그인 제외)와 `quit` |

> **상태: 이전 작업 중.** 브라우저 엔진을 [mac-pilot](https://github.com/Froloth/mac-pilot)(`mac-cu`)의 `browser` 도구에서 이곳으로 옮기고 있습니다. Xcode 시뮬레이터와 Apple 기기 자동화를 [GestureHub](https://github.com/Froloth/GestureHub)로 옮긴 것과 같은 방식입니다. BrowserHub 1.0.0이 나오기 전까지는 mac-cu의 `browser` 도구를 사용하세요. 계획과 진행 상황은 [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md)에 있습니다.

## extension 엔진 쓰기

`extension`은 BrowserHub Chrome 확장(ID `mkdhchfcbldgnifojkannikdicnnakmd`)과 네이티브 메시징 호스트 `dev.browserhub.host`(`browserctl --native-host`)를 거쳐, 로그인된 사용자 본인의 Chrome 프로필에서 동작합니다. mac-cu 확장과 함께 설치해도 서로 응답하지 않습니다.

```sh
scripts/install-extension.sh        # .build/release/browserctl 빌드, 확장 복사, 호스트 등록
```

그다음 BrowserHub가 쓸 Chrome 프로필에서 한 번만: `chrome://extensions` → 개발자 모드 켜기 → 압축해제된 확장 프로그램 로드 → `~/Library/Application Support/BrowserHub/chrome-extension`. MCP 서버는 스크립트가 보여 준 것과 같은 `browserctl`로 등록합니다(호스트는 그 실행 파일만 받습니다). 스크립트는 Chrome 설정을 바꾸지 않고, `--uninstall`로 자기 파일을 지웁니다.

```sh
.build/release/browserctl --engine extension tabs
.build/release/browserctl --engine extension page
```

BrowserHub가 탭에서 처음 동작하면 Chrome이 BrowserHub가 브라우저를 디버깅 중이라는 안내 막대를 보여 줍니다. 그 막대에서 취소하면 브라우저를 다시 열 때까지 그 탭에서 멈추고 다시 붙지 않습니다. 5분 동안 쓰지 않으면 분리합니다. 여러 Chrome 프로필에 확장이 있으면 프로필마다 소켓이 따로 있고, `--profile <id>`로 하나를 고릅니다(오류 문구에 목록이 나옵니다). 페이지 스크립트는 격리된 월드에서만 실행하고 입력은 CDP `Input.*`으로만 보내며 `Runtime.enable`을 보내지 않으므로, 페이지에 자동화 신호가 보이지 않습니다.

## devtools 엔진 써 보기

`devtools`는 디버깅용입니다. 별도 Chrome 프로필을 loopback 디버깅 포트로 띄우므로 페이지가 알아챌 수 있습니다(`navigator.webdriver`가 `true`).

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

## 요구 사항

- macOS 26 이상, 빌드에는 Xcode
- 서드파티 라이브러리 없음: Swift, 표준 라이브러리, Apple 프레임워크만 사용

## 라이선스

GNU General Public License v3.0 — [LICENSE](LICENSE)를 참고하세요. mac-pilot에서 옮긴 코드의 저작자 표시는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.
