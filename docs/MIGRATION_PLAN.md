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
- [x] **Q3. Safari의 `js`.** 결정(2026-12-12): 거부한다. Safari의 AppleScript `do JavaScript`는 격리된 월드 없이 페이지 메인 월드에서만 실행되므로(BH-3 시험 구현에서 확인), `js` 요청은 실행 전에 `effect: refused`로 돌려보낸다. 페이지 읽기와 신뢰된 입력(macOS 입력 이벤트)은 허용한다. BrowserHub 자체의 읽기 스크립트는 전역·속성·래퍼를 남기지 않는 즉시 실행 식이다. 남는 한계: 메인 월드라서 내장 함수를 바꿔치기한 페이지는 이 읽기 호출을 관찰할 수 있다. Chrome의 `execute javascript`는 격리된 월드에서 실행되므로 Chrome의 `js`는 허용한다(DOM만 본다).
- [x] **Q4. 입력기가 켜진 상태의 `fill`.** 결정(2026-12-12): 거부를 유지한다. 한국어처럼 키를 조합하는 입력 소스가 선택되어 있으면 `fill`은 입력 전에 거부하고, BrowserHub는 입력 소스 설정을 바꾸지 않는다.
- [x] **Q5. BH-3 실제 검사 방식.** 결정(2026-12-12): 엔진 계약(앞 창의 탭)은 그대로 두고 window id 고정 옵션은 추가하지 않는다. 사용자가 검사 동안 Chrome·Safari 창을 닫거나 최소화하고, `scripts/apple-events-live-check.py`는 최소화되지 않은 창이 하나라도 있으면 시작하지 않는다(창 개수만 세고 제목·URL·탭은 읽지 않음). 앞선 실행 네 번은 검사용 창을 만든 뒤 사용자의 기존 Chrome 창이 다시 앞으로 와서 안전장치에 걸려 멈췄다.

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

- [x] 의존: BH-2. BH-2는 #2로 머지됐다.
- [x] 파일: `Sources/BrowserKit/AppleEvents*.swift`, 관련 테스트. 2026-12-12: `AppleEvents.swift`, `AppleEventsPage.swift`, `AppleEventsInput.swift`, `Tests/BrowserKitTests/AppleEventsTests.swift`.
- [ ] 변경: Chrome·Chromium·Safari AppleScript 경로, "Apple Events의 JavaScript 허용" 꺼짐 안내, 창 스크린숏(화면 기록 권한), 앱 승인. 권한 주체는 `BrowserHub.app`이다.
- [ ] 결과: 사용자 로그인 상태의 Chrome과 Safari에서 탭·페이지·클릭·입력이 된다.
  - 2026-12-12 live-21 Chrome: 탭·페이지·클릭과 기존 값을 바꾸는 `fill`이 모두 됐다. ⌘A가 전체를 선택했다(격리 월드 선택 범위 0+5/5, 값 "Ada Lovelace"). 이벤트는 모두 isTrusted였고 마지막 신호는 0이었다. 가린 창 거부는 두 방향 모두 확인했다(Chrome 위 Safari 창, Safari 위 Chrome 창. 문구에 가린 앱 이름만 넣는다).
  - 남은 문제(Safari): 빈 필드 `fill` 뒤 AX가 웹 영역 폭을 창보다 넓은 3634로 보고해(위치 80,132와 높이 731은 정상), 두 번째 `fill`과 클릭을 입력 전에 거부한다(live-14·21·22). 고친 뒤 푸시한다.
    - 원인(live-22): 실제 키 입력이 `signals.html`의 events 줄을 길게 만들어 문서가 가로로 넓어지면, Safari AX는 웹 영역 크기로 문서 크기(3634×731, 높이는 가로 스크롤 막대 17만큼 줄어듦)를 보고한다. 부모 AXScrollArea는 뷰포트 크기(1100×748) 그대로였다. 키 입력 없이 값을 넣는 원본 경로에서는 웹 영역이 1100×748로 유지됐다.
    - 수정(2026-12-12, 실제 검사 전): 웹 영역 크기가 뷰포트와 맞지 않으면, 바로 위 AXScrollArea가 같은 규칙(가로·세로 배율 차 1% 이내)으로 뷰포트에 맞고 창 안에 완전히 들어 있을 때만 그 프레임을 좌표 기준으로 쓴다. 아니면 지금처럼 입력 전에 거부한다. 페이지 좌표는 `getBoundingClientRect`(뷰포트 기준)라 가로로 스크롤돼도 스크롤 영역 원점에서 잰다. 가림 확인은 웹 영역 프레임으로, 위치 재확인과 창 계약은 그대로 거친다. 요소 중심이 스크롤 막대 위(`visualViewport` 밖)에 있으면 "뷰포트 밖"으로 거부한다.
  - 창 계약(2026-12-12 결정): `click`·`fill`·`key`는 마지막으로 `page`를 읽은 창에만 보낸다. 아직 `page`를 읽지 않았거나(어느 창에 들어갈지 확인하지 않은 `key`도 포함), 앞 창이 다르거나, 앞 창 ID를 읽지 못하면 입력 전에 거부한다(창 ID만 비교). `page`와 Chrome `js`는 그 순간의 앞 탭을 읽는다.
- [x] 단위: 스크립트 생성과 따옴표 처리, 설정 꺼짐 판정. 2026-12-12: `swift test` 76개 통과(요소 재확인 규칙, 흔적 없는 스크립트, 수정 키 순서, 선택 실패 시 거부 포함).
- [x] 자동화 신호: Chrome과 Safari에서 `signals.html` 신호 0개(입력은 macOS 입력 이벤트 또는 동등한 신뢰 경로). 2026-12-12 `scripts/apple-events-live-check.py`: BrowserHub의 마지막 신호는 Chrome 0(live-10·14·16), Safari 0(live-14·16)이고 모든 이벤트가 isTrusted다. 같은 실행에서 mac-cu 6965390 `apple_events`는 Chrome 10(신뢰되지 않은 이벤트 6, `data-mcu` 4), Safari 18(전역 3, console 래퍼 4, `data-mcu` 4, 신뢰되지 않은 이벤트 6, activationWithoutInput 1). Safari에서 입력 전 `page` 직후에는 1이 나온다(activationWithoutInput). live-22에서 이 1은 어떤 스크립트도 보내기 전(AX로 읽은 신호 줄)에 이미 있었고 BrowserHub·원본 두 경로에서 같았다. 검사 도구가 창을 여는 방식(`make new document`)이 페이지를 활성화한 것으로, 엔진이 아니라 검사 도구의 한계다. 그래서 검사 스크립트는 스크립트 전 값을 기준선으로 남기고 `page` 뒤와 마지막 신호의 증가분으로 판정한다. 신뢰된 입력 뒤에는 0이다.
- [x] 실제: Chrome과 Safari 각각 `tabs` → `page` → `fill` → 값 확인. 설정이 꺼진 브라우저에서는 탭 조작만 되고 `page`는 안내와 함께 거부. 2026-12-12 live-14: 두 브라우저 모두 빈 필드에 `fill` 뒤 값이 일치했다. 가린 버튼은 입력 전에 거부했다(원본은 클릭함). 기존 값을 바꾸는 `fill`은 아직 성공하지 못했다(아래 결과 항목).
  - 설정 꺼짐(2026-12-12): Chrome Guest 창(설정이 꺼진 상태로 시작)에서 live-10과 live-14 두 번 모두 `tabs`는 되고 `page`는 켜는 방법을 알리며 거부했다. Guest 창을 쓴 뒤 Chrome이 `--new-window` 요청에 AppleScript 창 목록에 없는 창(1024×822)을 띄워 이후 검사 창을 열 수 없었으므로, 이후 실행에서 Guest 검사는 `--guest-check`를 줄 때만 한다. Safari 설정은 전역 설정이라 사용자 설정을 바꾸지 않고는 검사할 수 없다.
- [x] 성능: BH-1 기준과 같은 페이지로 `page` 지연을 mac-cu 2.3.0 `apple_events`와 비교, 20% 초과 증가 시 실패. 2026-12-12 live-21(`Tests/Fixtures/page.html`, 도구 자체의 시간, 30회 중앙값): Chrome 33.5 대 108.0 ms(−69%), Safari 35.5 대 42.5 ms(−16%). 둘 다 통과. Chrome은 live-16(33 대 34 ms)과 live-18(33 대 42 ms)에서도 통과했다. 읽기 전용 스크립트는 5초 안에 답이 없으면 한 번 다시 보낸다(live-21에서 1번, 안내 문구로 알림).
  - 무응답: Chrome·Safari가 가끔 JavaScript 실행 요청 한 건에 답하지 않는다. 데몬은 `AESendMessage`의 `mach_msg`에서 기다렸고, 같은 순간 osascript로 보낸 1+1에는 바로 답했다(live-20). 원본에서도 같은 무응답이 났다: live-23 Chrome 측정에서 mac-cu 6965390의 18번째 `page` 호출이 120,121 ms 뒤 `AppleEvent timed out (-1712)`로 끝났다. 앞 17번은 30~124 ms였고, 직후 osascript 1+1은 98 ms에 답했다. 그러니 무응답은 BrowserHub 전송 경로 때문이 아니라 브라우저 쪽 현상이다. 원본은 재시도 없이 AppleScript 기본 대기 시간 120초를 기다리고, BrowserHub는 읽기 전용 스크립트에 5초 대기와 1회 재시도를 쓴다(live-22: 재시도 3번 모두 답을 받음).
  - live-24 뒤: JavaScript가 아닌 AppleScript 속성 읽기도 답하지 않았다(Chrome `id of front window`, 20초). 그래서 상태를 바꾸지 않는 읽기는 모두 같은 규칙(5초 + 1회 재시도, 안내 문구)을 쓴다: page·viewport·필드 종류·포커스·값·선택 범위·스크롤 없는 hit test, 앞 창 ID, 탭 목록, `network`·`cookies`의 고정 읽기. 다시 보내지 않는 것: `js`(호출자 코드), 탭 열기·이동·선택·닫기·새로 고침·뒤로·앞으로, 스크롤할 수 있는 hit test, 입력. 앞 창 ID를 재시도 뒤에도 못 읽으면 입력 전에 거부한다.
  - 중간에 멈춘 입력 액션(live-24 뒤): `click`·`fill`·`key`가 일부 입력을 보낸 뒤 멈추면 문구가 이미 보낸 입력을 적고("Already sent in this fill: moved the pointer to element 1, clicked element 1; it typed nothing."), "sent no input"은 "sent no more input"이 된다. 구조화된 결과는 `effect: partial`과 `sent` 목록이다(mac-cu의 effect 값). 입력 전 거부는 그대로 `effect: refused`다.
  - fill의 클릭 뒤 창 확인(live-25 뒤): live-24(Chrome)와 live-25(Safari)에서 fill 4번 중 1번이 클릭 직후 ⌘A 전의 AppleScript `id of front window`에 두 번 답을 받지 못해 `partial`로 멈췄다(타자 0). 이제 클릭 전 창 확인(AppleScript 창 ID) 때 화면에서 찾은 창의 접근성 요소가 브라우저의 주 창(AppleScript의 앞 창)과 같으면 그 창을 고정하고, 클릭 뒤에는 브라우저에 묻지 않고 접근성으로 확인한다: 앞 앱이 그 브라우저이고, 포커스된 창이 고정한 창과 같은 접근성 요소이며, 그 프레임의 창이 하나뿐이고 window number가 같다. 다른 앱·다른 창(프레임만 같은 창 포함)이면 타자 전에 거부한다. 고정하지 못했거나 접근성이 답하지 못하면 예전처럼 AppleScript 창 ID를 묻고(5초 + 1회 재시도), 그래도 못 읽으면 `partial`로 거부한다. 이 대체 경로를 쓰면 결과에 "window checked with … after the click"을 붙인다. `click`과 `key`에는 자기 입력 뒤의 창 재확인이 없다(입력 전에만 확인하고, `click`의 포인터 이동 뒤 재확인은 페이지 hit test다).
  - 검사 스크립트(live-23 뒤): 도구 호출마다 제한 시간(원본 30초, BrowserHub 60초)을 두고, 넘기면 스크립트가 띄운 그 프로세스만 멈추고 다음 호출에서 다시 띄운다. 측정에서 실패한 호출은 순번·시간·오류로 남기고, 무응답이 나면 그 도구의 남은 측정 호출을 보내지 않는다. 중앙값은 성공한 호출로 내고 판정에 표본 수와 무응답 횟수를 적는다. 어느 쪽이든 표본이 10개 미만이면 "비교 불가"다. 원본의 측정·시나리오 실패는 기록만 하고 BrowserHub 측정과 시나리오는 계속한다.

## BH-4 `extension` 엔진과 네이티브 호스트 (운영자 검토)

- [ ] 의존: BH-2, Q2
- [ ] 파일: `chrome-extension/*`, `Sources/BrowserKit/Extension*.swift`, `Sources/browserctl/NativeHost.swift`, 설치 스크립트
- [ ] 변경: 새 확장 키와 이름 "BrowserHub", 호스트 `dev.browserhub.host`, 프로필별 소켓 분리, 메시지 크기 제한, 디버깅 막대 취소 처리.
- [ ] 결과: 사용자 Chrome에서 실제 마우스·키 입력, `await` JS, 네트워크·응답 본문이 된다.
- [ ] 단위: 소켓 경로 검증, 호스트 메시지 크기 제한, 프로필별 소켓 이름.
- [ ] 자동화 신호: 사용자 Chrome에서 `signals.html` 신호 0개.
- [ ] 실제: Chrome 프로필 두 개에 확장을 설치하고 각 프로필에서 `page`·`click`. 한 프로필이 다른 프로필의 소켓을 지우지 않는다. mac-cu 확장과 동시에 설치된 상태에서도 서로 응답하지 않는다.
- [ ] 성능: `extension` `page` 지연을 mac-cu 2.3.0과 비교.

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

- P2는 `devtools`만 측정했다(BH-1). `extension`·`apple_events`는 BH-3·BH-4 전에 측정한다.
- `devtools`의 `navigator.webdriver` `true`가 `--remote-debugging-port` 때문인지(디버깅 포트 없이 띄운 Chrome과의 비교)
- Codex에서 `browserctl mcp` 사용(BH-2, Codex CLI 없음)
- BH-3 이후 PR의 실제·성능 항목(아직 측정 전)
