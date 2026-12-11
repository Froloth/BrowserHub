# mac-cu `browser` → BrowserHub 이전 계획

목표: mac-pilot(`mac-cu`) 2.3.0의 `browser` 도구(`apple_events`, `extension`, `devtools` 엔진), Chrome 확장과 네이티브 메시징 호스트를 BrowserHub로 옮긴다. BrowserHub 1.0.0이 기능 동등성을 증명한 다음에 mac-pilot 4.0.0에서 브라우저 기능을 제거한다(3.0.0은 OpenAI `decide`/`verify` 제거). GestureHub 분리(mac-pilot 2.0.0)와 같은 순서다.

원본 기준점: `Froloth/mac-pilot` `6965390` (mac-computer-use 2.3.0)
- `mac-cu-src/Browser.swift` (856줄): 세 엔진, 페이지 스크립트, `browserTool`, 네이티브 호스트 `runNativeHost`
- `chrome-extension/` (`manifest.json`, `background.js` 99줄)
- `tests/browser-safety-selfcheck.swift`, `references/browser.md`, `setup.py`의 `install_chrome_extension`
- 결합 지점: `main.swift`(도구 스키마·디스패치·네이티브 호스트 진입), `Daemon.swift`(브라우저 자원 대기열), `CoordinationQueue.swift`(`.browser(engine)`), 접근성 세션·앱 승인·창 캡처(`apple_events` 스크린숏). `decidePage`·`verifyPage`·`pageForDecide`는 옮기지 않는다(Q1).

## 핵심 원칙: 웹사이트가 AI·자동화로 의심하지 않는다

BrowserHub의 가장 중요한 요구 사항이다(2026-12-12). BrowserHub는 사용자의 실제 브라우저에서 사용자 본인이 조작할 때와 구분되지 않는 경로로만 동작한다. 기능 동등성보다 이 원칙이 앞선다. 원본 동작이 원칙과 충돌하면 원본을 옮기지 않고 다시 설계한다.

| 규칙 | mac-cu 2.3.0에서 어긋나는 곳 (`Browser.swift`) |
| --- | --- |
| 입력은 신뢰된 이벤트(`isTrusted: true`)만 쓴다: CDP `Input.*` 또는 macOS 입력 이벤트. 페이지 스크립트의 `click()`·`dispatchEvent`로 입력하지 않는다. | `apple_events`의 `click`(`el.click()`), 모든 엔진의 `fill` 폴백(`input`·`change` 합성 이벤트) |
| 페이지 메인 월드에 전역 값, 래퍼, 속성을 남기지 않는다. 읽기 스크립트는 격리된 월드(isolated world)에서 실행하고, 요소 번호는 BrowserHub 쪽에 보관한다. | `window.__mcuLog`, `console.*` 래퍼, `window.__mcuPage`, `window.__mcuNextId`, DOM `data-mcu` 속성 |
| 자동화 전용 신호를 켜지 않는다: `navigator.webdriver`, `--enable-automation`, 자동화 안내 막대, `Runtime.enable` 탐지 흔적. | `devtools`의 `Runtime.enable`, 원격 디버깅 포트로 띄운 별도 프로필 |
| 사용자 프로필과 로그인을 그대로 쓰는 엔진(`extension`, `apple_events`)을 기본으로 한다. `devtools`(별도 프로필)는 디버깅 전용이다. | `devtools`가 권장 엔진처럼 문서화된 부분 |

경계: CAPTCHA와 사람 확인 화면은 풀거나 우회하지 않고 사용자에게 넘긴다. 다른 사람이나 기기로 위장하는 지문 조작, 계정 대량 생성, 요청 속도 제한 우회는 만들지 않는다. 사용자 권한 안에서 사용자 대신 하는 작업만 다룬다.

검증: 저장소 안의 로컬 탐지 점검 페이지(`Tests/Fixtures/signals.html`)가 각 엔진에서 다음을 기록한다. `navigator.webdriver`, 클릭·입력 이벤트의 `isTrusted`, 메인 월드 전역 객체와 `console` 함수의 변경, DOM 속성 변화, CDP 연결 탐지 흔적. 모든 엔진 PR의 실제 검증에 이 페이지의 결과를 넣고, 하나라도 자동화 신호가 보이면 그 PR은 실패다.

예외(소유자 결정, 2026-12-12): `devtools`는 디버깅 전용 엔진이므로 원격 디버깅 포트로 띄운 별도 Chrome에서 생기는 `navigator.webdriver = true` 하나만 허용한다. 이 신호를 숨기는 플래그나 스크립트는 쓰지 않는다. 사용자 브라우저를 쓰는 `extension`과 `apple_events`에는 예외가 없다.

`js` 액션은 격리된 월드에서만 실행한다(소유자 결정, 2026-12-12). DOM은 읽을 수 있고, 페이지 자체의 JavaScript 변수는 읽지 않는다.

## 구조 (GestureHub 선례)

| GestureHub | BrowserHub |
| --- | --- |
| `GestureKit` 라이브러리 | `BrowserKit`: 엔진, 페이지 스크립트, 대기열, 도구 디스패치 |
| `gesturectl` CLI, `gesturectl mcp` | `browserctl` CLI, `browserctl mcp`, `browserctl --native-host` |
| `GestureHub.app` 메뉴 막대 앱 | `BrowserHub.app`: 권한, 세션·대기열 상태, 확장 설치 안내 |
| 번들 ID `dev.gesturehub.GestureHub` | `dev.browserhub.BrowserHub`, 네이티브 호스트 이름 `dev.browserhub.host` |

## 운영자 결정 (PR 착수 전)

- [x] **Q1. 페이지 `decide`/`verify`(OpenAI 전송)를 옮길지.** 결정(2026-12-12): 옮기지 않는다. 제어하는 에이전트 외의 곳으로 화면·페이지를 보내는 기능은 BrowserHub와 mac-cu 모두에서 제거한다. mac-cu의 `decide` 도구와 `verify`는 mac-pilot 3.0.0에서 따로 제거한다(BrowserHub 이전과 독립).
- [x] **Q2. 확장 ID.** 결정(2026-12-12): 새 확장 키(새 ID), 이름 "BrowserHub", 호스트 `dev.browserhub.host`. 이전 기간에 mac-cu 확장과 함께 설치되어도 서로 응답하지 않는다.

## 프로토타입으로 정할 것

- **P2. 엔진별 자동화 신호** (BH-1 안에서 시작, BH-3·BH-4 전 완료): `signals.html`을 mac-cu 2.3.0의 세 엔진과 BrowserHub 엔진으로 각각 열어 신호를 표로 비교한다. 격리된 월드 실행, `Runtime.enable` 없이 콘솔·예외 수집, CDP `Input`으로 입력하는 방식을 시험 구현으로 확인한다.
- **P1. 세션 간 조정 방식** (BH-2 전): (a) `BrowserHub.app`이 데몬으로 소켓·대기열을 소유하고 `browserctl mcp`가 클라이언트로 붙는 방식(mac-cu 방식), (b) `browserctl mcp` 프로세스마다 파일 잠금으로 조정하는 방식. 두 에이전트 세션이 같은 Chrome에 `click`을 동시에 보내는 시나리오로 두 방식을 모두 실행해, 순서 보장과 `coordination.waiting` 알림을 비교한다.
  - 결론(2026-12-12): **(a) 데몬.** 두 방식을 `browserctl mcp`에 시험 구현해(커밋 2357965) `Tests/Fixtures/queue.html`(버튼마다 클릭 처리 약 400 ms)에서 세 세션 A·B·C가 100 ms 간격으로 `click`했다. 둘 다 5/5 라운드 순서 `A,B,C`, B·C 대기 약 0.31·0.63초, A의 결과에 B·C가 `coordination.waiting`으로 표시됐다. 차이: A의 MCP 프로세스를 클릭 도중 SIGKILL하면 (a)는 A의 클릭이 데몬 안에서 끝난 뒤 B가 시작하고(B 대기 0.31초), (b)는 커널이 잠금을 바로 풀어 A의 입력이 처리 중인데 B가 들어간다(B 대기 0.12초). (a)는 모든 세션이 CDP 연결·선택 탭·network 기록을 공유하고, (b)는 프로세스마다 연결이 따로라 상태 파일로 탭 선택을 맞춰야 한다. 데몬을 호출 사이에 죽이면 다음 호출이 재시작까지 144~161 ms, 호출 도중에 죽이면 그 호출은 `effect: unverifiable` 오류이고 다음 호출은 256~260 ms. 한 세션 `page` 지연 중앙값은 (a) 0.64~0.86 ms, (b) 0.44 ms. BH-5 메뉴 막대 앱은 같은 데몬을 품어 대기열을 메모리에서 바로 보여 줄 수 있다.

## PR 순서와 의존 관계

```
BH-0 ─ BH-1 ─ BH-2 ─┬─ BH-3 ─┐
                    └─ BH-4 ─┴─ BH-5 ─ BH-6 ─ MP-1
```

- BH-3과 BH-4는 BH-2 다음에 서로 독립적으로 진행한다(파일이 겹치지 않음: `AppleEvents*.swift` / `Extension*.swift`, `chrome-extension/`).
- 운영자 검토가 필요한 PR: BH-4(확장 재설치), BH-5(메뉴 막대 UI), MP-1(호환성 깨짐).

---

## BH-0 리포 골격과 계획

- [x] 의존: 없음
- [x] 파일: `LICENSE`(GPL-3.0), `README.md`, `README.ko.md`, `AGENTS.md`, `THIRD_PARTY_NOTICES.md`, `docs/MIGRATION_PLAN.md`
- [x] 결과: 퍼블릭 리포 `Froloth/BrowserHub`에 계획과 규칙이 있다.
- [x] 검증: GitHub 라이선스 API가 `GPL-3.0`을 반환한다. BrickleRex MIT 고지가 mac-pilot 원본과 같다.

## BH-1 BrowserKit 핵심과 `devtools` 엔진

- [x] 의존: BH-0
- [x] 파일: `Package.swift`, `Sources/BrowserKit/*`, `Sources/browserctl/main.swift`, `Tests/BrowserKitTests/*`, `Tests/Fixtures/signals.html`·`page.html`, `scripts/devtools-live-check.sh`·`compare-mac-cu.py`·`build-mac-cu-baseline.sh`
- [x] 변경: `Browser.swift`의 공통 부분(페이지 스크립트, 순위 후 자르기, `jsString`, `ownedDebuggerURL`, `selectedDevToolsPage`)과 `devtools` 엔진을 옮긴다. 접근성·승인·결정 의존은 프로토콜 경계로 분리한다. CLI: `browserctl --engine devtools page|open|click|fill|js|network|quit`.
  - 핵심 원칙 때문에 원본과 달라진 계약: 페이지 스크립트와 `js`는 격리된 월드에서만 실행한다(`js`는 DOM만 보고 페이지 변수는 못 본다). 요소 번호는 격리된 월드에 두고 `data-mcu`·`window.__mcu*`를 쓰지 않는다. `fill`은 실제 클릭 → `cmd+a` → `Input.insertText`(빈 텍스트는 Backspace)이고 합성 `input`·`change`를 보내지 않는다. 선택 메뉴 `fill`은 거부한다. 탭이 보이지 않을 때 `click`은 스크립트 클릭 대신 거부한다. `Runtime.enable`을 보내지 않으므로 `console`은 거부한다. `Runtime.evaluate`에 `userGesture`를 주지 않는다(입력 없는 사용자 활성화 흔적). `back`·`forward`는 `Page.navigateToHistoryEntry`. `verify`는 Q1에 따라 거부한다. 결과 앞의 `Window:` 줄(접근성)은 `BrowserHost` 경계로 비워 둔다.
  - 한 번 실행하는 `browserctl`을 위해 소유 Chrome의 pid·시작 시각·실행 파일·포트·대상·격리 월드를 상태 파일(`BROWSERHUB_HOME`)에 두고, 다음 실행은 pid 동일성·lsof 리스너·loopback URL을 다시 확인한 뒤에만 붙는다. `--batch`(JSON 줄)는 한 프로세스에서 페이지 변화와 `network` 기록을 유지한다.
- [x] 결과: `browserctl`만으로 별도 프로필 Chrome을 열고 페이지를 읽고 클릭할 수 있다.
- [x] 단위: `browser-safety-selfcheck`의 모든 사례를 `swift test`로 옮겨 통과(가린 요소 클릭 거부, 소유 포트, 대상 선택, 순위·자르기 안내). 2026-12-12 `swift test` 21개 통과. 원본 사례 중 소켓 경로 100바이트 제한은 `extension` 엔진과 함께 BH-4로, `pageForDecide`는 Q1로 옮기지 않았고, 숨은 탭의 스크립트 클릭 사례는 거부 사례로 바꿨다. 격리된 월드 실행, `Runtime.enable` 미전송, DOM 속성 쓰기 0, `fill`의 입력 순서를 새로 검사한다.
- [x] 실제: 로컬 정적 페이지(링크·버튼·입력·가림 요소 포함)를 `devtools`로 열어 `page` → `fill` → `click` → 값 확인, 가린 버튼 `click`은 전송 전 거부. `quit` 뒤 Chrome 프로세스 0개. 2026-12-12 `scripts/devtools-live-check.sh`(감시자: 마감 120초, 주 Chrome 1개 예산): 단계마다 별도 `browserctl` 프로세스로 `fill` → `click` 뒤 값 `Ada Lovelace`, 가린 버튼은 `Element 3 is covered by span#overlay "overlay".`로 거부되고 결과 문구는 그대로, `quit` 뒤 그 프로필 프로세스 0개.
- [x] 자동화 신호: `signals.html`에서 메인 월드 전역·`console` 변경·DOM 속성 0개, 클릭·입력 `isTrusted` 모두 `true`. mac-cu 2.3.0 `devtools`의 같은 측정값을 함께 적는다. 결과: BrowserHub 1개(`navigator.webdriver`, 위 `devtools` 예외), mac-cu 원본 7개(PR #1).
  - 2026-12-12 측정(`scripts/compare-mac-cu.py`): BrowserHub는 전역 추가 0, `console` 변경 0, DOM 속성 변화 0, 신뢰되지 않은 이벤트 0, 입력 없는 사용자 활성화 0이지만 `navigator.webdriver`가 `true`다(`SIGNALS 1`). 원인은 `--remote-debugging-port`로 띄운 별도 Chrome으로 보이며 따로 분리해 확인하지 않았다. 숨기는 플래그는 쓰지 않는다. 원본 6965390 코드는 `SIGNALS 7`(`navigator.webdriver` `true`, 전역 `__mcuPage`·`__mcuNextId`, `data-mcu` 속성 변화 4건). 설치된 mac-cu 2.3.0은 아래 성능 항목의 이유로 측정하지 못했다. 페이지의 `Runtime.enable` 탐지(console 인자 직렬화)는 원본에서도 반응하지 않아, `Runtime.enable` 부재는 단위 테스트(보낸 CDP 메서드 기록)로만 확인했다.
- [x] 성능: 같은 페이지에서 mac-cu 2.3.0 `browser page`(devtools)의 지연 시간과 출력 글자 수를 먼저 측정한다. 지연 중앙값이 20% 넘게 늘거나 출력이 늘면 실패.
  - 설치된 mac-cu 2.3.0은 macOS 27.2에서 `devtools` 첫 호출부터 `Not connected to the devtools Chrome.`로 실패한다(URLSession이 WebSocket 요청 URL을 `http://`로 보고해 `originalRequest?.url == endpoint` 비교가 틀림). 그래서 기준은 6965390의 `Browser.swift`·`Support.swift`를 그 한 줄만 고쳐 컴파일한 것이다(`scripts/build-mac-cu-baseline.sh`, 접근성 `Window:` 줄 없음).
  - 2026-12-12, `Tests/Fixtures/page.html`(요소 64개, 6415자), `page` `tree:"full"` 30회(예열 3회), 요청 쓰기부터 응답 읽기까지, 둘 다 최적화 빌드, 한 프로세스 유지. 지연 중앙값 원본 1.30·1.19·1.22 ms, BrowserHub 1.36·1.21·1.22 ms(차이 +4.6%·+1.7%·0%). 출력 6415자로 같다. 반복 `page`(변화 없음)는 원본 1.46·1.44 ms, BrowserHub 1.44·1.41·1.42 ms, 둘 다 71자.

## BH-2 `browserctl mcp`와 세션 조정

- [x] 의존: BH-1, P1
- [x] 파일: `Sources/BrowserKit/MCP.swift`, `Sources/BrowserKit/Coordination.swift`, `Sources/BrowserKit/Daemon.swift`, `Sources/browserctl/main.swift`, `Tests/BrowserKitTests/MCPCoordinationTests.swift`, `Tests/Fixtures/queue.html`, `scripts/check-mcp-tools.py`·`mcp-sessions-check.py`·`agent-registration-check.py`
- [x] 변경: mac-cu 2.3.0과 같은 `browser` 도구 스키마(액션 20개, `engine`, `tab`, `element`, `read`, `tree`, `wait`)를 MCP로 제공한다. P1 결과에 따라 대기열을 옮긴다. `initialize`에 짧은 `instructions`를 둔다.
  - 스키마는 mac-cu 3.0.0(`main`)의 `browser`와 같다(2.3.0에서 `verify`만 뺌, Q1). 설명 문구만 BrowserHub 상태에 맞췄다. 아직 없는 엔진(`apple_events`, `extension`)과 `console`은 `isError`와 `structuredContent.kind: "unsupported"`로 거부한다.
  - `browserctl daemon`(필요할 때 `browserctl mcp`가 띄우고, 마지막 클라이언트 뒤 60초에 끝남)이 엔진과 대기열을 소유한다. `browserctl mcp`, 한 번 실행하는 `browserctl`, `--batch`가 모두 그 클라이언트다. 쓰기 액션만 `browser:<engine>`을 FIFO로 잡고 읽기 액션은 기다리지 않는다(mac-cu와 같음). 보유자 결과에 `coordination.waiting`, 기다린 세션 결과에 `coordination.waited_seconds`(BrowserHub 추가)를 넣는다. 연결이 끊긴 세션과 죽은 프로세스의 보유·대기는 바로 푼다. `browserctl status`가 보유자와 대기열을 보여 준다.
- [x] 결과: Claude Code가 `browserctl mcp`를 등록해 `devtools` 엔진을 쓸 수 있다(2.1.339, 이번 실행 전용 등록으로 `open`·`page` 확인). Codex 등록 검사는 소유자 결정(2026-12-12)으로 BH-6으로 옮겼다(이 Mac에 Codex CLI 없음). `coordination.waited_seconds`는 BrowserHub에만 있는 필드로 유지한다(소유자 결정).
  - Claude Code 2.1.339: 2026-12-12 `scripts/agent-registration-check.py`(일회성 `--strict-mcp-config --mcp-config`, 사용자 설정 변경 없음, 감시자 아래)에서 `open` → `page`로 `Tab: BrowserHub static page … (complete)`, 요소 64개. 정리 뒤 프로세스 0개.
  - Codex: 이 Mac에 Codex CLI가 없어 측정하지 못했다.
- [x] 단위: `tools/list` 스키마가 mac-cu 2.3.0 `browser`와 같은 액션·엔진 열거값을 가진다(`check-mcp-tools.py`와 같은 방식의 검사). 2026-12-12: `swift test` 30개 통과(BH-2에서 9개 추가: 스키마, FIFO 순서와 보유자에게 보이는 대기자, 시간 초과 `busy`, 죽은 보유자 교체, 연결 끊김 해제, 세션 결과 모양, `verify` 거부). `scripts/check-mcp-tools.py`가 mac-pilot `main`의 정의를 Swift로 실행해 비교: 액션 20개·엔진 3개·속성·타입·`required` 같음, `verify` 없음. 6965390과는 `verify` 하나만 다르다.
- [x] 실제: 두 MCP 세션이 같은 엔진에 쓰기 액션을 보내면 두 번째가 대기하고 `coordination.waiting`을 받는다. 순서대로 끝난다. 2026-12-12 `scripts/mcp-sessions-check.py`(감시자: 마감 180초, 이 실행의 주 Chrome 1개·데몬 1개 예산): 세 세션 5/5 라운드 `A,B,C`, 끝난 시각 약 0.41·0.83·1.25초, 대기 0·0.31·0.63초, A의 결과에 B·C가 대기 1·2번으로 표시. 세션 비정상 종료·데몬 재시작은 P1 결론과 같다. `console`은 거부. `quit` 뒤 Chrome·데몬 0개. BH-1 `devtools-live-check.sh`도 데몬을 거쳐 다시 통과했다.
- [x] 성능: `tools/list` 응답 크기를 mac-cu `browser` 도구 정의 크기 이하로 유지. `browser` 정의 1433 B(mac-cu 3.0.0 1442 B, 정렬된 키·공백 없는 JSON). `initialize` 안내 289자.

## BH-3 `apple_events` 엔진

- [ ] 의존: BH-2
- [ ] 파일: `Sources/BrowserKit/AppleEvents*.swift`, 관련 테스트
- [ ] 변경: Chrome·Chromium·Safari AppleScript 경로, "Apple Events의 JavaScript 허용" 꺼짐 안내, 창 스크린숏(화면 기록 권한), 앱 승인. 권한 주체는 `BrowserHub.app`이다.
- [ ] 결과: 사용자 로그인 상태의 Chrome과 Safari에서 탭·페이지·클릭·입력이 된다.
- [ ] 단위: 스크립트 생성과 따옴표 처리, 설정 꺼짐 판정.
- [ ] 자동화 신호: Chrome과 Safari에서 `signals.html` 신호 0개(입력은 macOS 입력 이벤트 또는 동등한 신뢰 경로).
- [ ] 실제: Chrome과 Safari 각각 `tabs` → `page` → `fill` → 값 확인. 설정이 꺼진 브라우저에서는 탭 조작만 되고 `page`는 안내와 함께 거부.
- [ ] 성능: BH-1 기준과 같은 페이지로 `page` 지연을 mac-cu 2.3.0 `apple_events`와 비교, 20% 초과 증가 시 실패.

## BH-4 `extension` 엔진과 네이티브 호스트 (운영자 검토)

- [x] 의존: BH-2, Q2
- [x] 파일: `chrome-extension/manifest.json`·`background.js`, `Sources/BrowserKit/Extension.swift`·`ExtensionHost.swift`, 엔진 등록 몇 줄(`BrowserTool.swift`, `Daemon.swift`, `MCP.swift` 설명, `main.swift`의 호스트 진입), `scripts/install-extension.sh`, `scripts/extension-live-check.py`, `scripts/build-mac-cu-baseline.sh`(확장 엔진과 원본 호스트 추가), `Tests/BrowserKitTests/ExtensionTests.swift`·`ExtensionScriptTests.swift`. 계획의 `Sources/browserctl/NativeHost.swift`는 만들지 않았다: 호스트는 시험할 수 있게 `BrowserKit`에 두고 `main.swift`는 한 줄로 넘긴다.
- [x] 변경: 새 확장 키와 이름 "BrowserHub", 호스트 `dev.browserhub.host`, 프로필별 소켓 분리, 메시지 크기 제한, 디버깅 막대 취소 처리.
  - 확장 ID `mkdhchfcbldgnifojkannikdicnnakmd`(manifest에는 공개 키만). 개인 키는 저장소 밖에 있다(보관 위치는 소유자 결정 대기). Chrome은 호스트를 확장 origin을 인자로 실행하고, `browserctl`은 그 origin(또는 `--native-host`)을 보고 호스트로 동작하며 BrowserHub origin이 아니면 끝난다.
  - 핵심 원칙 때문에 원본과 달라진 점: 페이지 작업은 `CDPEngine`을 그대로 쓴다(격리된 월드, `Input.*`, `userGesture` 없음). 확장은 `Network.enable`만 보내고 `Runtime.enable`·`Page.enable`은 보내지 않는다(원본은 `Network`·`Runtime`·`Page`). 확장이 허용하는 CDP 명령은 `CDPEngine`이 보내는 9개뿐이고, `Runtime.evaluate`는 실행 컨텍스트(격리된 월드)가 없거나 `userGesture`·`includeCommandLineAPI`가 있으면 거부한다. 그래서 `console`은 devtools처럼 거부한다.
  - 소켓: 확장이 프로필마다 임의 id(16자리 hex)를 정해 hello로 보내고, 호스트는 `chrome-sockets/<id>.sock`만 만든다. 같은 프로필의 이전 소켓만 교체하고, 끝날 때 inode가 자기 것일 때만 지운다. 클라이언트는 다른 프로필 소켓을 지우지 않고 연결만 시험한다. 경로는 100바이트 미만(표준 위치에서 홈 폴더 이름 16바이트까지). 호스트는 같은 사용자의 같은 실행 파일(`browserctl`) 연결만 받는다.
  - 크기: 호스트 → Chrome 1 MiB(Chrome 한도, 넘으면 전송 전 `invalidRequest`), Chrome → 호스트 64 MiB(헤더 길이 검사), 확장은 64 MiB 넘는 응답을 오류로 바꾼다.
  - 디버깅 막대 취소(`canceled_by_user`): 그 탭 id를 `chrome.storage.session`에 두어 서비스 워커가 다시 시작해도 브라우저를 다시 열 때까지 다시 붙지 않고 `refused`로 거부한다. 5분 유휴 뒤 분리. 프로필이 여럿이면 `profile` 인자(mac-cu와 같이 스키마에는 없음)로 고른다.
  - 설치: `scripts/install-extension.sh`가 확장 파일을 `~/Library/Application Support/BrowserHub/chrome-extension`에 복사하고 `<Chrome 데이터 폴더>/NativeMessagingHosts/dev.browserhub.host.json`을 쓴다. Chrome에 확장을 설치하거나 설정을 바꾸지 않는다. 사용자가 압축해제된 확장 프로그램 로드를 한 번 한다.
- [x] 결과: Chrome에서 실제 마우스·키 입력, `await` JS(격리된 월드), 네트워크·응답 본문이 된다. 임시 프로필에서 확인했고, 사용자 Chrome은 소유자 설치 뒤 확인한다.
- [x] 단위: 소켓 경로 검증, 호스트 메시지 크기 제한, 프로필별 소켓 이름. 2026-12-12 `swift test` 44개 통과(BH-4에서 14개 추가): 98바이트 통과·100바이트(`가`×33) 거부, 1 MiB·64 MiB 경계, 프로필 id 검증, 가짜 확장과 실제 Unix 소켓으로 왕복·초과 요청 거부·오류 종류 유지·다른 실행 파일 거부, 프로필 A 종료가 B 소켓을 지우지 않음·같은 프로필의 새 호스트 소켓을 이전 호스트가 지우지 않음, manifest의 키 → ID·이름·권한 5개, `background.js`의 허용 명령이 `CDPEngine`이 보내는 명령과 같음. `background.js`를 JavaScriptCore에서 가짜 `chrome` API로 실행해 hello, `Runtime.enable`·컨텍스트 없는 `Runtime.evaluate` 거부, 취소 뒤 재부착 없음, 5분 유휴 분리를 확인.
- [ ] 자동화 신호: 사용자 Chrome에서 `signals.html` 신호 0개. 소유자 설치 뒤 관리 세션이 측정한다.
  - 2026-12-12 임시 프로필 측정(`scripts/extension-live-check.py`): 전역 추가 0, `console` 변경 0, DOM 속성 변화 0, 신뢰되지 않은 이벤트 0, CDP 흔적 0, 입력 없는 사용자 활성화 0, 이벤트는 모두 `isTrusted: true`. `navigator.webdriver`는 `true`였지만 검사 장치 때문이다: Chrome 137 이후 브랜드 Chrome은 `--load-extension`을 무시하고, CDP `Extensions.loadUnpacked`(`--remote-debugging-pipe --enable-unsafe-extension-debugging`)로 올린 확장은 재시작하면 사라져서, 확장을 올린 그 세션에서 측정했다. 엔진이 건드리지 않은 새 탭에서도 `navigator.webdriver`가 `true`였다(대조군). 사용자 Chrome(압축해제된 확장 로드, 디버깅 플래그 없음)과의 차이는 이 플래그, 설치 경로(CDP 대 Chrome 화면), 프로필(빈 임시 프로필)이다. 디버깅 안내 막대는 두 경우 모두 나온다.
  - 같은 세션의 mac-cu 2.3.0 원본 `extension`(6965390 확장과 원본 호스트): `SIGNALS 7`(`navigator.webdriver` 1, 전역 `__mcuPage`·`__mcuNextId`, `data-mcu` 속성 변화 4건).
  - 이 측정은 `devtools`의 열린 질문에 대한 부분 답이기도 하다: 디버깅 포트가 아니라 파이프로 띄워도 `navigator.webdriver`가 `true`다.
- [x] 실제: Chrome 프로필 두 개에 확장을 설치하고 각 프로필에서 `page`·`click`. 한 프로필이 다른 프로필의 소켓을 지우지 않는다. mac-cu 확장과 동시에 설치된 상태에서도 서로 응답하지 않는다.
  - 2026-12-12 `scripts/extension-live-check.py`(감시자: 마감 420초, 프로필마다 주 Chrome 1개, BrowserHub 호스트 2개, mac-cu 호스트 1개, 데몬 1개 예산; 사용자 프로필은 건드리지 않음): 두 프로필 각각 `page` → `fill` → `click` 뒤 값 `Ada Lovelace`, 가린 버튼은 `Element 3 is covered by span#overlay "overlay".`로 거부. `profile` 없이 부르면 두 id를 보여 주며 거부. 프로필 2의 Chrome을 닫으면 프로필 2 소켓만 사라지고 프로필 1 소켓은 같은 inode로 남아 동작하며, 다시 열어도 그대로. 프로필 1에 두 확장을 함께 올렸을 때 BrowserHub 호스트는 BrowserHub origin으로만, mac-cu 호스트는 mac-cu origin으로만 실행됐고, mac-cu 클라이언트를 BrowserHub 소켓에 붙이면 호스트가 거부하고, BrowserHub를 mac-cu 소켓 폴더로 돌리면 "does not answer"(mac-cu 소켓 이름은 프로필 id 형식이 아님). 정리 뒤 이 실행의 프로세스 0개.
  - 디버깅 막대의 취소 버튼은 실제로 누르지 못했다(아래 "아직 증명하지 못한 것"). 동작은 단위 테스트로만 확인했다.
- [x] 성능: `extension` `page` 지연을 mac-cu 2.3.0과 비교. 2026-12-12 같은 세션·같은 프로필, `Tests/Fixtures/page.html` `page` `tree:"full"` 30회(예열 3회), 각자 자기 탭을 앞에 둔 상태, 한 프로세스 유지(BrowserHub는 `browserctl --batch` → 데몬 → 호스트, 원본은 6965390 기준 빌드 → 원본 호스트). 지연 중앙값 원본 2.00·1.58·1.64 ms, BrowserHub 1.67·1.50·1.59 ms(−16%·−5%·−3%). 출력 6595자로 같다. 처음 구현(호출마다 소켓 연결·모든 소켓 시험)은 +35% 이상이어서 연결 유지와 소켓 시험 결과 재사용으로 고쳤다.

## BH-5 BrowserHub.app (운영자 검토)

- [ ] 의존: BH-3, BH-4
- [ ] 파일: `Sources/BrowserHub/*`, 서명·공증 스크립트
- [ ] 변경: 메뉴 막대 앱(버전, 연결된 세션과 대기열, 권한 상태와 안내, 확장 설치 안내, 종료). 필요할 때 `browserctl mcp`가 앱을 백그라운드로 실행한다.
- [ ] 결과: 사용자가 권한과 확장 상태를 한곳에서 확인한다.
- [ ] 실제: 감시자(마감 시간, 프로세스 수 제한) 아래에서 앱을 띄워 메뉴 항목과 접근성 레이블 확인, 종료 후 프로세스 0개.
- [ ] 성능: 해당 없음(유휴 CPU 0.5% 이하 확인).

## BH-6 에이전트 스킬, 플러그인, 1.0.0 릴리스

- [ ] 의존: BH-5
- [ ] 파일: `skills/browserhub/SKILL.md`, 참고 문서, 플러그인 매니페스트, `docs/CAPABILITY_LEDGER.md`, README
- [ ] 변경: mac-cu `references/browser.md`의 엔진 선택·인증·입력 규칙을 옮기고 트리거 문구를 맞춘다.
- [ ] 결과: 새 세션의 에이전트가 브라우저 작업에 BrowserHub를 고른다.
- [ ] 실제: 새 Claude Code와 Codex 세션에서 도구 목록과 스킬 노출 확인(Codex의 `browserctl mcp` 등록 검사 포함, BH-2에서 옮김), 기능 대장에 측정한 항목과 `not measured` 항목을 구분.

## MP-1 mac-pilot 4.0.0: 브라우저 기능 제거 (운영자 검토, 다른 리포)

- [ ] 의존: BH-6 릴리스
- [ ] 파일(mac-pilot): `Browser.swift` 삭제, `main.swift`·`Daemon.swift`·`CoordinationQueue.swift`의 브라우저 경로, `chrome-extension/`, `setup.py` 확장 설치, `references/browser.md`, 테스트, 매니페스트·README·CHANGELOG
- [ ] 변경: `browser` 도구를 제거하고, 설치 프로그램이 기존 네이티브 호스트 매니페스트와 확장 폴더를 지운다. 이전 안내 문서를 쓴다.
- [ ] 결과: mac-cu 도구는 `get_app_state`, `act`, `tutor` 세 개(`decide`는 mac-pilot 3.0.0에서 먼저 제거).
- [ ] 단위: `check-mcp-tools.py`가 네 도구를 확인, 전체 `scripts/check.sh` 통과.
- [ ] 실제: 설치된 mac-cu 3.0.0과 BrowserHub 1.0.0을 함께 등록한 새 세션에서 브라우저 작업이 BrowserHub로 처리된다.

## 아직 증명하지 못한 것

- P2는 `devtools`(BH-1)와 `extension`(BH-4, 임시 프로필, 위 검사 장치의 `navigator.webdriver` 제외)만 측정했다. `apple_events`는 BH-3에서 측정한다.
- `extension`을 디버깅 플래그 없는 Chrome에서 측정한 신호(소유자의 실제 Chrome 설치 뒤 관리 세션이 측정)
- 디버깅 막대에서 실제로 취소를 눌렀을 때의 동작(사용자 Chrome과 이름이 같은 검사용 Chrome을 데스크톱 자동화로 구별할 수 없어 누르지 못함)
- `devtools`의 `navigator.webdriver` `true`가 `--remote-debugging-port` 때문인지(디버깅 포트 없이 띄운 Chrome과의 비교)
- Codex에서 `browserctl mcp` 사용(BH-2, Codex CLI 없음)
- BH-3 이후 PR의 실제·성능 항목(아직 측정 전)
