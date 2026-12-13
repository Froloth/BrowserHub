# BrowserHub

macOS에서 AI 에이전트가 데스크톱 브라우저를 다루는 도구입니다. CLI(`browserctl browser <동작>`)와 MCP 서버(`browserctl mcp`)에서 네 가지 실행 경로를 제공합니다. 합쳐 들어온 FrolothBrowser의 자동화 Chrome 명령도 `browserctl`에 있습니다(`browserctl snapshot`, `browserctl har`, `browserctl tui` 등).

| 실행 경로 (`engine`) | 브라우저 | 할 수 있는 일 |
| --- | --- | --- |
| `apple_events` | 사용자의 Chrome, 다른 Chromium 브라우저, Safari(로그인 유지) | 탭, 번호 붙은 페이지 요소, macOS 입력으로 하는 클릭·입력·키, JavaScript, 읽을 수 있는 쿠키, 창 스크린숏 |
| `extension` | BrowserHub Chrome 확장을 설치한 사용자의 Chrome | 실제 마우스·키 입력, `await` JavaScript, 네트워크 요청과 응답 본문, 모든 쿠키 |
| `devtools` | BrowserHub가 띄우는 별도 프로필의 Chrome | 위 기능 전부(사용자 로그인 제외)와 `quit` |
| `automated_chrome` | 이름 있는 세션마다 헤드리스 Chrome 한 개 | 자동화 Chrome CLI·터미널 UI와 같은 세션에서 브라우저 조작 |

**설계 목표**는 Chrome 확장 없이 Chromium과 WebKit으로 웹 작업을 수행하는 것입니다. [표준 용어집](docs/GLOSSARY.md), [작업 설계](docs/AGENT_BROWSER_PLAN.md), [기능 검증 대장](docs/CAPABILITY_LEDGER.md)에서 현재 지원 범위와 계획을 구분해 볼 수 있습니다.

**독립 백엔드(실험 단계, AB-04).** `engine` 대신 `backend: "chromium"`(`BROWSERHUB_AUTOMATED_CHROME`로 고정한 Chromium만 쓰며, 설치된 Chrome으로 넘어가지 않습니다) 또는 `backend: "webkit"`(데몬 안의 WKWebView)을 지정합니다. 독립 설치 launcher에서는 둘 다 지정하지 않으면 Chromium을 씁니다. 세션은 창 없이 실행되고, 세션 이름에서 만든 영속 프로필(`bh-auto-…`)을 씁니다(남기지 않으려면 `profile: "private"`). 확장 프로그램은 쓰지 않습니다. 기존 엔진 네 가지는 독립 백엔드가 같은 기능을 갖출 때까지 유지합니다. Chromium 백엔드는 사이트가 자동화임을 알 수 있습니다. 설치·업그레이드·되돌리기는 [docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)와 [docs/CHROMIUM_RUNTIME.md](docs/CHROMIUM_RUNTIME.md)에 있습니다.

**제어권 인계.** 제어권은 사람만 가져가고 돌려줍니다. Chromium은 `browserctl tui --session live`에서 `t`로 가져오고 `h`로 돌려줍니다. WebKit은 `browserctl browser --backend webkit --session live control take`로 가져오면 창이 나타나고, 창에서 작업한 뒤 `control release`로 돌려주면 창이 다시 숨겨집니다. 돌려받은 뒤 에이전트는 페이지를 다시 읽고 입력합니다. 인계 중에 기다리던 쓰기는 다시 실행하지 않고 거절합니다.

> **상태: 이전 작업 중.** 브라우저 엔진을 [mac-pilot](https://github.com/Froloth/mac-pilot)(`mac-cu`)의 `browser` 도구에서 이곳으로 옮기고 있습니다. Xcode 시뮬레이터와 Apple 기기 자동화를 [GestureHub](https://github.com/Froloth/GestureHub)로 옮긴 것과 같은 방식입니다. BrowserHub 1.0.0이 나오기 전까지는 mac-cu의 `browser` 도구를 사용하세요. 계획과 진행 상황은 [docs/MIGRATION_PLAN.md](docs/MIGRATION_PLAN.md)에 있습니다.

## BrowserHub 메뉴 막대 앱

BrowserHub.app을 열거나 MCP 서버에 `BrowserHub.app/Contents/MacOS/browserctl mcp`를 등록하세요. 지구본을 눌러 **연결된 세션**을 펼치면 세션 이름과 프로세스 ID가 보입니다. **쓰기 대기** 숫자는 순서를 기다리는 요청만 셉니다. 펼치면 엔진별로 실행 중인 작업과 대기 순서가 표시됩니다. 팝오버가 열려 있는 동안 목록이 갱신됩니다. Esc로 팝오버를 닫거나 **BrowserHub 종료**(⌘Q)로 데몬까지 종료할 수 있습니다. 다음 호출 때 다시 시작할 수 있습니다.

- **권한** 항목을 누르면 시스템 설정으로 이동합니다. 마우스·키보드 입력에는 손쉬운 사용, 스크린숏에는 화면 기록 권한이 필요합니다. 자동화 권한은 브라우저마다 따로 확인하세요. Apple 이벤트로 페이지를 조작할 때는 브라우저에서 Apple 이벤트의 JavaScript 실행도 허용하세요.
- 앱을 계속 사용할 위치에 옮긴 다음 **설치 파일 보기**를 누르세요. Finder에서 `install-extension.command`를 실행하세요. **설정 방법**을 펼치면 Chrome에서 따라 할 순서를 볼 수 있습니다. 설치 파일은 앱 안의 실행 파일을 호스트로 등록하고 Chrome에서 불러올 폴더를 알려 줍니다. ‘다른 설치본에 연결됨’이 표시되면 등록 후 확장 프로그램을 새로고침하세요. 앱을 옮기면 재등록해야 합니다.
- 기존 단독 CLI에서 전환할 때는 사용 중인 세션을 마치고 데몬이 종료된 후 앱을 여세요. 같은 폴더를 사용하는 데몬이 실행 중이면 메뉴가 뜨지 않습니다. MCP, Chrome 호스트, CLI는 모두 앱 안의 같은 실행 파일을 사용하세요. 아래 설치 방법은 단독 CLI용입니다.

[빌드와 서명 방법](README.md#browserhub-menu-bar-app)

## extension 엔진 쓰기

`extension`은 BrowserHub Chrome 확장(ID `mkdhchfcbldgnifojkannikdicnnakmd`)과 네이티브 메시징 호스트 `dev.browserhub.host`(`browserctl --native-host`)를 거쳐, 로그인된 사용자 본인의 Chrome 프로필에서 동작합니다. mac-cu 확장과 함께 설치해도 서로 응답하지 않습니다.

```sh
scripts/install-extension.sh        # 릴리스 browserctl 설치, 확장 복사, 호스트 등록
```

그다음 BrowserHub가 쓸 Chrome 프로필에서 한 번만: `chrome://extensions` → 개발자 모드 켜기 → 압축해제된 확장 프로그램 로드 → `~/Library/Application Support/BrowserHub/chrome-extension`. 스크립트는 `browserctl`을 `~/Library/Application Support/BrowserHub/bin/browserctl`에 설치합니다. MCP 서버는 스크립트가 보여 주는 대로 그 파일로 등록합니다(호스트는 그 실행 파일만 받습니다). 바꾸는 파일은 `<이름>.bak-<시각>`으로 남깁니다. 스크립트는 Chrome 설정을 바꾸지 않고, `--uninstall`로 자기 파일을 지웁니다.

```sh
"$HOME/Library/Application Support/BrowserHub/bin/browserctl" browser --engine extension tabs
"$HOME/Library/Application Support/BrowserHub/bin/browserctl" browser --engine extension page
```

BrowserHub가 탭에서 처음 동작하면 Chrome이 BrowserHub가 브라우저를 디버깅 중이라는 안내 막대를 보여 줍니다. 그 막대에서 취소하면 브라우저를 다시 열 때까지 그 탭에서 멈추고 다시 붙지 않습니다. 5분 동안 쓰지 않으면 분리합니다. 여러 Chrome 프로필에 확장이 있으면 프로필마다 소켓이 따로 있고, 명령줄에서는 `--profile <id>`로 하나를 고릅니다(오류 문구에 목록이 나옵니다). MCP `browser` 도구에는 프로필 인자가 없으므로, MCP로 쓸 때는 확장을 한 프로필에서만 연결해 둡니다. 페이지 스크립트는 격리된 월드에서만 실행하고 입력은 CDP `Input.*`으로만 보내며 `Runtime.enable`을 보내지 않습니다. 임시 프로필로 한 로컬 점검(`Tests/Fixtures/signals.html`)에서 확장은 전역 객체, console 변경, DOM 속성, 신뢰되지 않은 이벤트, CDP 흔적을 남기지 않았습니다. 그 점검에서 `navigator.webdriver`가 `true`였던 것은 점검이 확장을 싣는 방식 때문이고, 보통 방법으로 연 Chrome에서의 측정은 아직 하지 않았습니다.

## apple_events 엔진 써 보기

`apple_events`는 지금 쓰는 브라우저를 로그인 상태 그대로 씁니다. 브라우저에서 **Apple Events의 JavaScript 허용**을 켜야 합니다(Chrome: 보기 > 개발자, Safari: 설정 > 고급 > 웹 개발자용 기능 보기를 켠 다음 개발자용 메뉴). 꺼져 있으면 탭 액션만 됩니다.

```sh
swift build
.build/debug/browserctl browser tabs                       # 기본은 Chrome
.build/debug/browserctl browser --browser safari page
.build/debug/browserctl browser --browser safari fill 3 "Ada Lovelace"
.build/debug/browserctl browser --browser safari click 4
```

페이지는 BrowserHub가 있는지 알 수 없습니다.

- 페이지 스크립트는 페이지에 아무것도 남기지 않는 식 하나입니다. 전역 값, 속성, 함수 래퍼가 없습니다. 요소 번호는 BrowserHub가 보관하고, 페이지 안의 위치와 태그·레이블·링크의 해시로 요소를 다시 찾습니다. 요소가 바뀌었으면 입력 전에 거부합니다.
- `click`, `fill`, `key`는 요소의 화면 위치에 보내는 macOS 마우스·키 이벤트입니다. 그 위치에서 브라우저 창이 가려지지 않아야 합니다. 가린 요소, 브라우저 위의 다른 창, 보이지 않는 탭, BrowserHub가 좌표를 맞출 수 없는 확대는 입력 전에 거부합니다. 사람이 클릭할 때처럼 포인터가 움직이고 브라우저가 앞으로 옵니다.
- `page`와 Chrome `js`는 그 순간의 앞 탭을 읽습니다. `click`, `fill`, `key`는 BrowserHub가 마지막으로 `page`를 읽은 창에만 보냅니다. 아직 `page`를 읽지 않았거나, 다른 창이 앞에 있거나 앞 창이 무엇인지 읽지 못하면(창 ID만 읽습니다) 입력 전에 거부합니다. 이때는 `page`로 다시 읽습니다.
- Chrome은 이 스크립트를 격리된 월드에서 실행하므로 Chrome의 `js`는 DOM만 봅니다. 전역 값을 추가하는 코드는 오류이고, 추가된 값은 지웁니다. Safari는 페이지의 메인 월드에서 실행하므로 Safari에서는 `js`를 거부합니다. 페이지 읽기와 입력은 됩니다.
- `console`은 거부합니다(페이지에 래퍼가 필요). `quit`은 `devtools` 전용입니다.

BrowserHub를 실행하는 앱에 자동화(브라우저), 손쉬운 사용(화면에서 페이지 찾기와 입력 보내기), `screenshot`에는 화면 및 시스템 오디오 녹음 권한이 필요합니다. 입력에는 ABC 같은 ASCII 입력 소스가 필요합니다. 한국어 같은 입력기가 선택되어 있으면 `fill`을 거부합니다.

## devtools 엔진 써 보기

`devtools`는 디버깅용입니다. 별도 Chrome 프로필을 loopback 디버깅 포트로 띄우므로 페이지가 알아챌 수 있습니다(`navigator.webdriver`가 `true`).

```sh
swift build
.build/debug/browserctl browser --engine devtools open https://example.org
.build/debug/browserctl browser --engine devtools page
.build/debug/browserctl browser --engine devtools click 0
.build/debug/browserctl browser --engine devtools quit
```

페이지 스크립트는 격리된 월드에서만 실행하고 입력은 CDP `Input.*`으로만 보내므로 페이지에 흔적을 남기지 않습니다. `console`과 `verify`는 쓸 수 없고, `js`는 격리된 월드에서 실행되며(DOM만 보이고 페이지 변수는 보이지 않음), `fill`은 선택 메뉴의 항목을 고르지 않습니다. 액션과 명령 목록은 `browserctl --help`에 있습니다.

## automated_chrome 엔진 써 보기

`automated_chrome`은 세션마다 하나씩 BrowserHub 데몬이 처음 쓸 때 띄우는 headless Chrome입니다(`--session`, 기본 `default`). 사이트는 이것이 자동화된 Chrome임을 알 수 있습니다(`navigator.webdriver`가 `true`이고 사용자 에이전트에 `HeadlessChrome`이 있음). 결과마다 이 사실을 적습니다. 자동화로 보이면 안 되는 작업은 `apple_events`로 합니다. 아래 자동화 Chrome 명령과 데몬의 세션, 제어 임대, 쓰기 대기열을 함께 쓰고, `devtools`처럼 페이지 스크립트는 격리된 월드에서만, 입력은 CDP `Input.*`으로만 보냅니다.

```sh
.build/debug/browserctl browser --engine automated_chrome --session work open https://example.org
.build/debug/browserctl browser --engine automated_chrome --session work page
.build/debug/browserctl browser --engine automated_chrome --session work quit
```

MCP 서버로 쓰기(도구는 `browser` 하나, 인자는 mac-cu `browser` 도구와 같고 `automated_chrome` 엔진과 그 `session`이 더해짐):

```sh
claude mcp add browserhub -- "$PWD/.build/debug/browserctl" mcp
```

모든 세션과 `browserctl` 실행은 필요할 때 시작되는 BrowserHub 데몬 하나를 거칩니다. 데몬이 Chrome을 소유하고, 한 엔진의 쓰기 액션은 한 번에 한 세션만 실행합니다. 나머지 세션은 기다리고(`wait`, 기본 15초), 엔진을 쥔 세션의 결과에는 기다리는 세션이 표시됩니다(`coordination.waiting`). `browserctl status`가 보유자와 대기열을 보여 줍니다.

## 자동화 Chrome 명령

[FrolothBrowser](https://github.com/Froloth/FrolothBrowser)는 git 기록과 함께 들어왔고(BH-7.1, BH-7.5b부터 소스는 루트 `Sources/`·`Tests/`에 있습니다), BH-7.4b부터 그 명령이 `browserctl`의 최상위 명령입니다. `automated_chrome` 엔진과 같은 세션별 headless Chrome을 같은 데몬과 쓰기 대기열로 다루고, `browser` 도구에 없는 기능을 더합니다. `snapshot`의 @eN 참조, HAR, 트레이스, 기록과 재생, 대화 상자, 다운로드, 사람에게 넘기기(`request-human`, `takeover`), 이름 있는 프로필입니다. `froloth-browser` 실행 파일은 없어졌고, 호환용 이름도 없습니다.

```sh
.build/debug/browserctl open https://example.org
.build/debug/browserctl snapshot
.build/debug/browserctl click @e3
.build/debug/browserctl tui                    # 같은 세션을 쓰는 터미널 브라우저
```

요소 번호는 `browserctl browser page`의 것이고, @eN 참조는 `browserctl snapshot`의 것입니다. `browserctl click 3`이나 `browserctl browser click @e3`처럼 둘을 섞으면 맞는 호출을 알려 주며 거부합니다. `browserctl tabs`처럼 `browser` 동작을 최상위에 쓴 경우도 같습니다. `browserctl daemon`은 데몬을 실행하고, `browserctl daemon status`와 `browserctl daemon stop`은 데몬을 확인하고 멈춥니다.

사이트는 이 Chrome이 자동화됐다는 것을 알 수 있습니다(`navigator.webdriver`, `HeadlessChrome`). 이 명령들은 Apple의 SwiftNIO와 Swift Argument Parser에 의존합니다([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 참고). 환경 변수는 `BROWSERHUB_`로 시작합니다. `BROWSERHUB_SESSION`, `BROWSERHUB_AUTOMATED_CHROME`(띄울 Chrome), `BROWSERHUB_ALLOW_DOMAINS`, `BROWSERHUB_DENY_DOMAINS`, `BROWSERHUB_NO_EVAL`, `BROWSERHUB_SEARCH_URL`, `BROWSERHUB_CFT_MANIFEST_URL`입니다. 예전 `FROLOTH_BROWSER_*` 이름은 읽지 않고, 설정돼 있으면 새 이름을 알려 주는 오류로 끝납니다. 예전 `froloth-browser` 홈의 이름 있는 프로필은 데몬이 시작할 때 BrowserHub 홈으로 복사하고, 예전 폴더는 그대로 둡니다. 전체 명령, 스키마, 구조와 결정 기록은 [docs/automated-chrome/](docs/automated-chrome/README.md)에 있습니다.

## 종료 코드

`browserctl`은 호출 종류에 따라 표 두 개를 씁니다.

| 코드 | `browserctl browser …`, `--batch`, 앞에 오는 `--engine` | 자동화 Chrome 명령 |
| --- | --- | --- |
| 0 | 성공 | 성공 |
| 1 | browser 도구의 오류(`isError`) | 동작 실패 |
| 2 | – | 사용법 오류(섞어 쓴 호출 포함) |
| 3 | – | 시간 초과 |
| 4 | – | 대상 없음 |
| 5 | – | 이동 실패 |
| 6 | – | 정책으로 차단 |
| 7 | – | 사람이 필요함 |
| 8 | – | 세션 오류 |
| 9 | – | 브라우저 오류 |
| 10 | – | 데몬 오류 |
| 64 | 사용법 오류(섞어 쓴 호출 포함) | – |
| 130 | – | 중단됨 |

## 요구 사항

- macOS 26 이상, 빌드에는 Xcode
- BrowserKit에는 서드파티 라이브러리가 없습니다. Swift, 표준 라이브러리, Apple 프레임워크만 사용합니다. BH-7.3부터 `browserctl`은 합친 데몬을 거쳐 Apple의 SwiftNIO도 링크합니다. 소유자가 Apple Swift 패키지를 허용했습니다. 제3자 패키지는 쓰지 않습니다.

## 라이선스

GNU General Public License v3.0 — [LICENSE](LICENSE)를 참고하세요. mac-pilot에서 옮긴 코드의 저작자 표시는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.
