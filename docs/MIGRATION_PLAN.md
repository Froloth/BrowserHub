# mac-cu `browser` → BrowserHub 이전 계획

목표: mac-pilot(`mac-cu`) 2.3.0의 `browser` 도구(`apple_events`, `extension`, `devtools` 엔진), Chrome 확장과 네이티브 메시징 호스트를 BrowserHub로 옮긴다. BrowserHub 1.0.0이 기능 동등성을 증명한 다음에 mac-pilot 4.0.0에서 브라우저 기능을 제거한다(3.0.0은 OpenAI `decide`/`verify` 제거). GestureHub 분리(mac-pilot 2.0.0)와 같은 순서다.

[표준 용어집](GLOSSARY.md)은 현재 도구의 `engine` 값과 목표 백엔드를 구분한다. [에이전트 중심 브라우저 설계](AGENT_BROWSER_PLAN.md)는 확장 없이 작업하는 구조를 제안한다. 이 설계만으로 BH-6 릴리스와 MP-1의 선후 관계, 기존 확장 지원 또는 완료 기준을 바꾸지 않는다. 검증 결과는 [기능 대장](CAPABILITY_LEDGER.md)에 기록한다.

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

- [x] 의존: BH-2, Q2
- [x] 파일: `chrome-extension/manifest.json`·`background.js`, `Sources/BrowserKit/Extension.swift`·`ExtensionHost.swift`, 엔진 등록 몇 줄(`BrowserTool.swift`, `Daemon.swift`, `MCP.swift` 설명, `main.swift`의 호스트 진입), `scripts/install-extension.sh`, `scripts/extension-live-check.py`, `scripts/build-mac-cu-baseline.sh`(확장 엔진과 원본 호스트 추가), `Tests/BrowserKitTests/ExtensionTests.swift`·`ExtensionScriptTests.swift`. 계획의 `Sources/browserctl/NativeHost.swift`는 만들지 않았다: 호스트는 시험할 수 있게 `BrowserKit`에 두고 `main.swift`는 한 줄로 넘긴다.
- [x] 변경: 새 확장 키와 이름 "BrowserHub", 호스트 `dev.browserhub.host`, 프로필별 소켓 분리, 메시지 크기 제한, 디버깅 막대 취소 처리.
  - 확장 ID `mkdhchfcbldgnifojkannikdicnnakmd`(manifest에는 공개 키만). 개인 키는 저장소 밖에 있다(보관 위치는 소유자 결정 대기). Chrome은 호스트를 확장 origin을 인자로 실행하고, `browserctl`은 그 origin(또는 `--native-host`)을 보고 호스트로 동작하며 BrowserHub origin이 아니면 끝난다.
  - 핵심 원칙 때문에 원본과 달라진 점: 페이지 작업은 `CDPEngine`을 그대로 쓴다(격리된 월드, `Input.*`, `userGesture` 없음). 확장은 `Network.enable`만 보내고 `Runtime.enable`·`Page.enable`은 보내지 않는다(원본은 `Network`·`Runtime`·`Page`). 확장이 허용하는 CDP 명령은 `CDPEngine`이 보내는 9개뿐이고, `Runtime.evaluate`는 실행 컨텍스트(격리된 월드)가 없거나 `userGesture`·`includeCommandLineAPI`가 있으면 거부한다. 그래서 `console`은 devtools처럼 거부한다.
  - 소켓: 확장이 프로필마다 임의 id(16자리 hex)를 정해 hello로 보내고, 호스트는 `chrome-sockets/<id>.sock`만 만든다. 같은 프로필의 이전 소켓만 교체하고, 끝날 때 inode가 자기 것일 때만 지운다. 클라이언트는 다른 프로필 소켓을 지우지 않고 연결만 시험한다. 경로는 100바이트 미만(표준 위치에서 홈 폴더 이름 16바이트까지). 호스트는 같은 사용자의 같은 실행 파일(`browserctl`) 연결만 받는다.
  - 크기: 호스트 → Chrome 1 MiB(Chrome 한도, 넘으면 전송 전 `invalidRequest`), Chrome → 호스트 64 MiB(헤더 길이 검사), 확장은 64 MiB 넘는 응답을 오류로 바꾼다.
  - 디버깅 막대 취소(`canceled_by_user`): 그 탭 id를 `chrome.storage.session`에 두어 서비스 워커가 다시 시작해도 브라우저를 다시 열 때까지 다시 붙지 않고 `refused`로 거부한다. 디버거뿐 아니라 그 탭을 바꾸는 `navigate`·`back`·`forward`·`reload`·`select_tab`·`close_tab`도 Chrome에 요청하기 전에 거부하고, 다른 탭은 그대로 쓴다. 5분 유휴 뒤 분리. 프로필이 여럿이면 명령줄에서 `--profile <id>`로 고른다. MCP `browser` 스키마에는 `profile`이 없으므로(mac-cu와 같고, `check-mcp-tools.py`가 `session` 밖의 추가를 막는다) MCP로 쓸 때는 확장을 한 프로필에서만 연결해 둔다. 여러 프로필이 연결된 채 부르면 연결된 id 목록과 이 안내로 거부한다.
  - 설치: `scripts/install-extension.sh`가 릴리스 `browserctl`(eyebuild가 있으면 저장소 밖에서 빌드)을 `~/Library/Application Support/BrowserHub/bin/browserctl`에 설치하고, 확장 파일을 `~/Library/Application Support/BrowserHub/chrome-extension`에 복사하고 `<Chrome 데이터 폴더>/NativeMessagingHosts/dev.browserhub.host.json`을 쓴다. Chrome에 확장을 설치하거나 설정을 바꾸지 않는다. 사용자가 압축해제된 확장 프로그램 로드를 한 번 한다.
- [x] 결과. 임시 Chrome 프로필에서 신뢰된 마우스·키 입력, 격리된 월드의 `await` JavaScript, 네트워크 이벤트와 응답 본문을 확인했다. 평소 쓰는 Chrome 프로필에서는 아래의 페이지 읽기와 입력 검사를 통과했다.
- [x] 단위: 소켓 경로 검증, 호스트 메시지 크기 제한, 프로필별 소켓 이름. 2026-12-12 `swift test` 44개 통과(BH-4에서 14개 추가): 98바이트 통과·100바이트(`가`×33) 거부, 1 MiB·64 MiB 경계, 프로필 id 검증, 가짜 확장과 실제 Unix 소켓으로 왕복·초과 요청 거부·오류 종류 유지·다른 실행 파일 거부, 프로필 A 종료가 B 소켓을 지우지 않음·같은 프로필의 새 호스트 소켓을 이전 호스트가 지우지 않음, manifest의 키 → ID·이름·권한 5개, `background.js`의 허용 명령이 `CDPEngine`이 보내는 명령과 같음. `background.js`를 JavaScriptCore에서 가짜 `chrome` API로 실행해 hello, `Runtime.enable`·컨텍스트 없는 `Runtime.evaluate` 거부, 취소 뒤 재부착 없음, 5분 유휴 분리를 확인.
- [x] 자동화 신호. 2026-12-12 소유자가 평소 쓰는 Chrome 프로필에 압축해제된 확장 프로그램을 직접 로드했다. 설치된 `e677eee` 릴리스 빌드로 루프백 HTTP의 `Tests/Fixtures/signals.html`을 검사한 결과 `SIGNALS 0`이었다. 일곱 항목(`webdriver`, `untrustedEvents`, `addedGlobals`, `changedConsole`, `attributeChanges`, `cdpTraces`, `activationWithoutInput`)이 모두 0이었다.
  - 2026-12-12 임시 프로필 측정(`scripts/extension-live-check.py`): 전역 추가 0, `console` 변경 0, DOM 속성 변화 0, 신뢰되지 않은 이벤트 0, CDP 흔적 0, 입력 없는 사용자 활성화 0, 이벤트는 모두 `isTrusted: true`. `navigator.webdriver`는 `true`였지만 검사 장치 때문이다: Chrome 137 이후 브랜드 Chrome은 `--load-extension`을 무시하고, CDP `Extensions.loadUnpacked`(`--remote-debugging-pipe --enable-unsafe-extension-debugging`)로 올린 확장은 재시작하면 사라져서, 확장을 올린 그 세션에서 측정했다. 엔진이 건드리지 않은 새 탭에서도 `navigator.webdriver`가 `true`였다(대조군). 사용자 Chrome(압축해제된 확장 로드, 디버깅 플래그 없음)과의 차이는 이 플래그, 설치 경로(CDP 대 Chrome 화면), 프로필(빈 임시 프로필)이다. 디버깅 안내 막대는 두 경우 모두 나온다.
  - 같은 세션의 mac-cu 2.3.0 원본 `extension`(6965390 확장과 원본 호스트): `SIGNALS 7`(`navigator.webdriver` 1, 전역 `__mcuPage`·`__mcuNextId`, `data-mcu` 속성 변화 4건).
  - 이 측정은 `devtools`의 열린 질문에 대한 부분 답이기도 하다: 디버깅 포트가 아니라 파이프로 띄워도 `navigator.webdriver`가 `true`다.
- [x] 실제: Chrome 프로필 두 개에 확장을 설치하고 각 프로필에서 `page`·`click`. 한 프로필이 다른 프로필의 소켓을 지우지 않는다. mac-cu 확장과 동시에 설치된 상태에서도 서로 응답하지 않는다.
  - 2026-12-12 `scripts/extension-live-check.py`(감시자: 마감 420초, 프로필마다 주 Chrome 1개, BrowserHub 호스트 2개, mac-cu 호스트 1개, 데몬 1개 예산; 사용자 프로필은 건드리지 않음): 두 프로필 각각 `page` → `fill` → `click` 뒤 값 `Ada Lovelace`, 가린 버튼은 `Element 3 is covered by span#overlay "overlay".`로 거부. `profile` 없이 부르면 두 id를 보여 주며 거부. 프로필 2의 Chrome을 닫으면 프로필 2 소켓만 사라지고 프로필 1 소켓은 같은 inode로 남아 동작하며, 다시 열어도 그대로. 프로필 1에 두 확장을 함께 올렸을 때 BrowserHub 호스트는 BrowserHub origin으로만, mac-cu 호스트는 mac-cu origin으로만 실행됐고, mac-cu 클라이언트를 BrowserHub 소켓에 붙이면 호스트가 거부하고, BrowserHub를 mac-cu 소켓 폴더로 돌리면 "does not answer"(mac-cu 소켓 이름은 프로필 id 형식이 아님). 정리 뒤 이 실행의 프로세스 0개.
  - 평소 쓰는 Chrome 프로필에서 `browserctl`로 검사 페이지를 읽고 `Ada Lovelace`를 입력한 뒤 Go 버튼을 클릭했다. 가려진 버튼의 클릭 요청은 거부됐다. 소유자가 Chrome 디버깅 안내 막대에서 취소를 누르자 다음 `page` 호출은 `The user stopped BrowserHub in this tab` 메시지와 함께 거부됐다. 기존 Chrome 주 프로세스와 네이티브 호스트가 각각 하나씩 남았다. 두 프로필 연결과 mac-cu 확장 동시 설치는 임시 프로필에서 확인했다.
- [x] 성능: `extension` `page` 지연을 mac-cu 2.3.0과 비교. 2026-12-12 같은 세션·같은 프로필, `Tests/Fixtures/page.html` `page` `tree:"full"` 30회(예열 3회), 각자 자기 탭을 앞에 둔 상태, 한 프로세스 유지(BrowserHub는 `browserctl --batch` → 데몬 → 호스트, 원본은 6965390 기준 빌드 → 원본 호스트). 지연 중앙값 원본 2.00·1.58·1.64 ms, BrowserHub 1.67·1.50·1.59 ms(−16%·−5%·−3%). 출력 6595자로 같다. 처음 구현(호출마다 소켓 연결·모든 소켓 시험)은 +35% 이상이어서 연결 유지와 소켓 시험 결과 재사용으로 고쳤다.
- [x] main 통합(2026-12-12, `c17f75b` 병합): BH-3(`apple_events`)·BH-7(`automated_chrome`, `CommandLineRoute`, `browserctl daemon`)과 함께 동작하도록 충돌을 풀었다. `BrowserTool`은 네 엔진을 모두 갖고, 데몬은 `ExtensionEngines`를 만든다. `browserctl`은 명령 해석 전에 Chrome의 호스트 실행(확장 origin 또는 `--native-host`)을 먼저 본다. 확장 사용 문구는 `browser` 정의 크기 한도 안에 맞췄다(`check-mcp-tools.py` 250바이트 추가, 한도 256; 안내문 392자, 한도 400).
  - 설치 스크립트: 바꾸는 파일은 내용이 다르면 `<이름>.bak-<시각>`으로 남기고 이름 바꾸기로 교체해, 실행 중인 호스트는 자기 파일을 그대로 쓴다. 설치 경로에 따옴표·백슬래시·제어 문자(탭, 줄바꿈 등)가 있으면 manifest를 쓰기 전에 거부한다. `--uninstall`은 자기가 설치한 파일 4개만 지우고, 폴더는 비었을 때만 `rmdir`로 지운다(재귀 삭제 없음). 임시 폴더에서 사용자 파일·백업이 남고, 열린 파일 핸들이 이전 내용을 읽는 것을 확인했다. `extension-live-check.py`는 `--bin`으로 미리 빌드한 파일을 받아 그 실행의 임시 폴더에 설치하고 그 사본으로 검사한다.
  - 검사: 전체 `swift test` 825개·152개 스위트 통과(main 808개·148개 스위트 + BH-4 17개·4개 스위트; 취소한 탭의 변경 거부·다른 탭 정상·워커 재시작 뒤 유지를 가짜 `chrome` API로 확인하는 3개는 수정 전 `background.js`에서 2개가 실패한다), 건너뜀 0개, Swift 경고 0개. strict lint 335개 파일 위반 0개. `extension-live-check.py`(릴리스 빌드, 임시 프로필 2개) PASS: 두 프로필 `fill`·`click`·가린 클릭 거부, `webdriver` 밖의 신호 0개(원본 mac-cu 6개), 프로필 2 종료·재실행 뒤 프로필 1 소켓 inode 유지, 다른 클라이언트 거부, 남은 프로세스 0개. `page tree:full` 30회 중앙값 mac-cu 1.70·2.00·1.79 ms 대 BrowserHub 1.73·2.07·1.76 ms(최대 +3.4%, 한도 +20%), 출력 6595자로 같다. 사용자 Chrome·프로필과 설치된 `~/Library/Application Support/BrowserHub/bin/browserctl`은 건드리지 않았다.
- [x] 후속 통합 검사. `e677eee`에서 MCP 버전 회귀 테스트를 포함해 Swift 테스트 826개가 152개 스위트에서 통과했다. 릴리스 빌드로 임시 Chrome 프로필 두 개를 검사했다. mac-cu 대비 `page` 지연 중앙값의 최대 비율은 1.177배로 한도인 1.20배 이내였고, 검사에서 띄운 프로세스는 모두 종료됐다. 이 계획 문서를 제외한 후속 PR의 모든 추적 파일은 검사한 커밋과 일치한다.
- [x] 운영자 검토. 소유자는 [PR #3](https://github.com/Froloth/BrowserHub/pull/3) 병합과 BrowserHub 릴리스 준비를 승인했다. PR은 `main`의 `313b57a`로 병합됐다.

## BH-5 BrowserHub.app (운영자 검토)

- [x] 의존: BH-3(#7), BH-4(#3, #13)
- [x] 파일: `Sources/BrowserHub/*`, 서명·공증 스크립트 `scripts/package-app.sh`. 로컬 임시 서명과 검증만 실행했다. Developer ID 서명과 공증은 미확인이다.
- [x] 변경: 메뉴 막대 앱(버전, 연결된 세션과 대기열, 권한 상태와 안내, 확장 설치 안내, 종료). 필요할 때 `browserctl mcp`가 앱을 백그라운드로 실행한다.
- [x] 결과: 사용자가 권한과 확장 상태를 한곳에서 확인한다.
- [x] 실제: 감시자(마감 시간, 프로세스 수 제한) 아래에서 앱을 띄워 메뉴 항목과 접근성 레이블 확인, 종료 후 프로세스 0개.
- [x] 성능: 해당 없음(유휴 CPU 0.5% 이하 확인).
  - 2026-12-12: 앱 번들의 `browserctl`이 호스트·MCP·데몬을 겸한다. 데몬 잠금을 획득한 프로세스만 메뉴를 띄운다. 앱에서 설치 파일을 열면 번들 안의 같은 실행 파일을 Chrome에 등록한다. 격리 폴더에서 등록·제거 후 앱 서명이 유효했다.
  - 감시자(45초, MCP 1개와 데몬 1개) 아래에서 임시 복사본을 실행했다. 한국어 메뉴와 접근성 레이블, 버전, 연결된 세션 1→2→1, 빈 대기열, 권한, 다른 경로의 호스트 표시를 확인했다. 첫 종료 검사는 스레드에 보낸 신호가 데몬에 닿지 않아 감시자가 정리했다. 프로세스에 직접 SIGTERM을 보내도록 고친 뒤 메뉴에서 종료하자 소켓과 프로세스가 모두 사라졌다. 유휴 6초 동안 `ps`의 CPU 시간 증가량은 표시 정밀도에서 0초였다.
  - 설치된 확장 호스트가 있는 환경에서 기존 테스트 두 개가 해당 호스트의 경로 검사에서 거부됐다. 확장 엔진에도 테스트용 폴더를 지정해 분리했다.
  - A안 [한눈에 보기](menu-design/DESIGN.md)를 선택해 메뉴를 팝오버로 바꿨다. 연결된 세션과 쓰기 대기 건수는 별도로 세며, 실행 중인 작업은 대기 건수에서 제외한다. 각 항목을 펼치면 전체 세션 이름·PID와 엔진별 실행 상태·대기 순서를 확인할 수 있다. 확장 프로그램 상태 아래에서 설치 파일을 바로 찾거나 설정 방법을 펼친다.
  - 앱 번들의 색상은 `actool`로 컴파일하고 SwiftPM에서는 같은 디자인 환경의 Swift 토큰을 직접 사용한다. [설계 지침](../.agents/skills/browserhub-menu-design/SKILL.md)에 검증 명령을 기록했다.
- [ ] 운영자 검토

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

- `devtools`의 `navigator.webdriver` `true`가 `--remote-debugging-port` 때문인지(디버깅 포트 없이 띄운 Chrome과의 비교)
- Codex에서 `browserctl mcp` 사용(BH-2, Codex CLI 없음)
- BH-3 이후 PR의 실제·성능 항목(아직 측정 전)

## BH-7 FrolothBrowser 통합

FrolothBrowser(`froloth-browser` CLI·MCP·터미널 브라우저, 자체 headless Chrome을 CDP 파이프로 조작)를 BrowserHub로 합친다. BH-1~BH-6의 순서와 별개로 진행하고, 이 절 밖의 기존 절은 고치지 않는다.

소유자 결정(2026-12-12):

- 최종 상태. 소유자는 이전 FrolothBrowser GitHub 저장소를 삭제하기로 결정했다. 로컬 체크아웃과 별도 실행 파일은 삭제했다. GitHub 저장소 삭제는 남아 있다. BrowserHub가 `browserctl` 실행 파일을 제공한다.
- 방식: 하위 폴더로 가져온 뒤 해체한다. `git subtree add --prefix=froloth-browser`(squash 없이)로 git 기록째 가져오고, 모듈별로 루트 패키지에 옮긴다.
- Froloth 소유 패키지(`Froloth/TerminalUI`)에는 의존해도 된다. TerminalUI는 별도 저장소로 남는다. 그 밖의 외부 의존(SwiftNIO, Swift Argument Parser)은 해체 단계에서 없앤다. (BH-7.3 설계 뒤 소유자 결정으로 바뀌었다. 아래 참고.)
- 가져온 코드는 GPL-3.0이다.
- 전용 Chrome(headless, 자체 프로필) 엔진의 지위(BH-7.1 측정 뒤 결정): **예외를 밝힌 작업 엔진**이다. 에이전트 전용 작업과 터미널 브라우저에 쓴다. 사이트가 자동화로 알아볼 수 있다는 사실(`navigator.webdriver`가 `true`, headless는 UA에 `HeadlessChrome`)을 문서와 도구 응답에 밝히고, 그 신호를 숨기는 위장은 만들지 않는다. 의심받으면 안 되는 작업은 사용자 브라우저 엔진(`apple_events`, `extension`)으로 한다.
- `browser` 도구 계약과 `froloth-browser` 호환 기간은 가져오기 뒤에 정한다.

소유자 결정(BH-7.3 설계 뒤):

- `browser` 도구: 동작 20개는 그대로 두고, 전용 Chrome 엔진 값 하나와 선택 인자 `session`만 더한다. 계약 변경은 BH-7.4에서 한다. 엔진 이름 제안은 `automated_chrome`이다(자동화된 브라우저라는 사실이 이름에 드러나고, 창을 띄워 다시 실행해도 틀리지 않는다).
- `froloth-browser` 호환 기간은 없다. BH-7.4에서 바로 끊는다. `froloth-browser` 이름 분기, `--tools froloth-v1`, `FROLOTH_BROWSER_*` 환경 변수 별칭을 만들지 않는다. 데이터는 지킨다: 예전 홈의 이름 있는 프로필은 새 홈으로 복사하고(예전 폴더는 남긴다), 예전 이름을 쓰면 무엇으로 바꾸라는 오류를 낸다.
- Apple이 내는 Swift 패키지(swift-nio, swift-argument-parser와 그 의존)와 Foundation은 외부 의존으로 보지 않고 허용한다. 제3자 패키지는 계속 금지한다. 그래서 BH-7.6(NIO·Argument Parser 제거)은 삭제했다(2026-12-12). NIO 의존은 데몬·전송 계층 안에 두고, BrowserKit 엔진 규약과 `browser` 도구로 번지지 않게 한다.
- 엔진 이름은 `automated_chrome`으로 한다(계약 반영은 BH-7.4).

### 임시 예외와 종료 조건

| 예외 | 범위 | 끝나는 조건 |
| --- | --- | --- |
| Apple Swift 패키지: SwiftNIO(swift-atomics, swift-collections, swift-system 포함), Swift Argument Parser | BH-7.3부터 루트 `Package.swift`(엔진 타깃(BH-7.5b부터 루트 `Sources/`), `HubDaemon`, `browserctl`). BrowserKit은 의존하지 않는다 | 예외가 아니게 됐다: 소유자가 Apple 패키지를 허용했다(2026-12-12). 제3자 패키지는 계속 금지한다 |
| 핵심 원칙 위반 코드: 모든 attach의 `Runtime.enable`, 메인 월드 스크립트(`@eN` 해석, 동작 가능성 검사, `eval`, `wait --fn`), `<select>`·날짜 입력·드래그의 합성 이벤트, JS 스크롤 대체 경로 | `froloth-browser/` 안 | BH-7.2에서 없앴다 |
| 밝힌 예외(작업 엔진): `navigator.webdriver`·`HeadlessChrome` UA가 보인다. 사용자가 켤 때만 `Runtime.enable`(`console capture on`)과 메인 월드 실행(`eval --main-world`, `wait --fn … --main-world`)을 쓴다 | 전용 Chrome 엔진. 세션 응답 `browser.detectable`, `console.capture` 응답 `detectable`, `page.eval` 응답 `world`, MCP 안내문과 도구 설명에 표시한다 | 엔진 지위를 바꾸는 소유자 결정 |
| 데몬 두 개(`froloth-browserd`, `browserctl daemon`)와 홈 두 개 | 해체 기간 | BH-7.3에서 끝났다. 예전 홈은 프로필을 복사해 온 원본으로만 남는다 |
| 하위 패키지 설정: Swift 6 strict, macOS 15, Linux CI | `froloth-browser/` | BH-7.3에서 하위 `Package.swift`를 지우고 타깃을 루트 패키지로 옮겼다(macOS 26). 엔진 타깃과 `HubDaemon`은 strict 설정을 그대로 쓴다. Linux 지원은 끝났다 |
| `froloth-browser/.github/workflows/ci.yml` | 하위 폴더에 있어 GitHub Actions가 실행하지 않는다 | BH-7.3에서 하위 패키지·Linux 지원과 함께 지웠다(`FrolothBrowser.xcworkspace`도). 검증은 각 PR에서 로컬로 한다 |

### BH-7.1 가져오기

- [x] 변경: `git subtree add --prefix=froloth-browser`(squash 없이)로 FrolothBrowser `main` `3a0a144`를 가져온다. `froloth-browser/LICENSE`(GPL-3.0), README의 라이선스 절, 루트 README·README.ko·`THIRD_PARTY_NOTICES.md`의 임시 의존 기록, 이 절을 더한다. TerminalUI는 형제 경로가 없으므로 `https://github.com/Froloth/TerminalUI.git` `0.2.2`(`a9a501c`)로 해석된다(`froloth-browser/Package.resolved`에 고정). 로컬 개발에서는 `TERMINAL_UI_PATH`로 바꿀 수 있다.
- [x] 기록: `git log --follow froloth-browser/Package.swift`가 FrolothBrowser 첫 커밋 `761909f`까지 이어진다.
- [x] 단위: 하위 패키지에서 `swiftlint lint --strict` 위반 0개. `swift test` 699개 통과(Chrome을 띄우지 않는 스위트 553개, headless Chrome·임시 프로필 스위트 `ABChromiumTests` 76개·`ABEndToEndTests` 70개). Swift 경고 0개, 테스트 뒤 남은 Chrome 0개. 루트 패키지 `swift test`는 그대로 통과한다.
- [x] 자동화 신호(2026-12-12, Chrome 159, `froloth-browser`의 기본 headless와 임시 홈): `Tests/Fixtures/signals.html`을 루프백 HTTP로 열었다(`froloth-browser open`은 `file://`을 받지 않는다). 감시자는 마감 300초, 주 Chrome 1개, 정리 뒤 Chrome·데몬·서버 0개였다.

  | 단계 | SIGNALS | 내역 |
  | --- | --- | --- |
  | `open` 뒤 | 1 | `webdriver 1`, 나머지 0 |
  | `snapshot`(읽기) 뒤 | 1 | 같음 |
  | `click @e3` 뒤 | 1 | 이벤트 `mousemove`·`mousedown`·`focusin`·`mouseup`·`click` 모두 `isTrusted: true` |
  | `fill @e2` 뒤 | 1 | `beforeinput`·`input` 신뢰됨 |
  | `type @e2` 뒤 | 1 | `keydown`·`beforeinput`·`input`·`keyup` 신뢰됨, 결과 `clicked with name "Ada Lovelace Jr"` |
  | 가린 버튼 `click @e4` | 1 | `element is obscured by another element`로 전송 전 거부 |
  | `eval`(메인 월드) 뒤 | 1 | 같음 |

  - `navigator.webdriver`: `true`. 원인은 `--remote-debugging-pipe` 또는 headless로 보이며, 두 경우를 따로 나눠 재지 않았다.
  - UA: `navigator.userAgent`에 `HeadlessChrome/159.0.0.0`이 그대로 보인다. `navigator.userAgentData.brands`는 `Google Chrome`, `Chromium`, `Not/A)Brand`이고 Headless 표기가 없다. `signals.html`은 UA를 세지 않으므로 이 신호는 위 표의 수에 들어 있지 않다.
  - `Runtime.enable`: 켜져 있다. 그 증거로 `console list`가 페이지 탐침의 `console.debug` 호출 141건을 받았다. 다만 `signals.html`의 탐침(`Error.stack` getter)은 반응하지 않았다(`cdpTraces 0`). BH-1 기록과 같이 이 탐침만으로는 Chrome 159에서 `Runtime.enable`을 잡지 못한다. `Runtime.enable` 부재는 BH-7.2에서 보낸 CDP 메서드 기록 테스트로 확인한다.
  - 메인 월드 실행(`DOM.resolveNode`의 `@eN` 해석, `Runtime.callFunctionOn`)은 전역·`console`·DOM 속성 변화를 남기지 않아 이 페이지에서 0으로 나왔다. 이것은 페이지 스크립트가 함수 호출을 감시할 수 없다는 뜻이 아니다. 원칙대로 격리된 월드로 옮긴다.
  - 측정하지 않은 것: `<select>`·날짜 입력·`draggable` 드래그의 합성 이벤트 경로(이 페이지에 그런 요소가 없다), 창을 띄운(headed) 실행, 사용자 Chrome에 붙는 `connect`.

### BH-7.2 원칙 위반 수정

- [x] 변경(`froloth-browser/` 안):
  - `Runtime.enable`: 기본 attach와 OOPIF 초기화에서 보내지 않는다. 새 메서드 `console.capture`(CLI `console capture on|off`, MCP `console_capture`)로 탭마다 켤 때만 보내고, 응답에 `detectable: ["Runtime.enable"]`을 담는다. 켜면 Chrome이 그전에 쌓인 메시지도 보낸다. 브라우저를 다시 띄우면 꺼진다. `console list`는 꺼져 있을 때 `capturing: false`와 안내 문장을 낸다.
  - 격리된 월드: `@eN`·`text=`·`role=` 해석(`DOM.resolveNode`에 `executionContextId`), 가림 검사, 포커스 프레임 찾기, 페이지 요약, readyState·텍스트·`--fn` 대기, 게이트 탐지, 이미지 위치, `eval`이 모두 `Page.createIsolatedWorld` 문맥에서 돈다. 메인 월드는 `page.eval`·`page.wait`의 `world: "main"`(CLI `--main-world`)으로만 쓰고, `page.eval` 응답의 `world`로 표시한다.
  - 신뢰된 입력: `<select>`는 드롭다운이면 포커스 뒤 라벨을 키로 쳐서(type-ahead) 고르고, 목록 상자면 옵션 좌표를 클릭한다(두 번째부터 macOS는 Meta, 그 밖은 Control). 고른 뒤 상태를 확인하고 다르면 `action_failed`다. Chrome type-ahead가 1초 안의 키를 이어 붙이므로 같은 탭의 연속 선택 사이에 1.1초를 둔다. `fill`은 `date`·`time`·`month`·`week`·`datetime-local`·`color`·`range`를 거부하고 `type`·`press`를 안내한다. `draggable` 드래그는 `Input.setInterceptDrags`로 브라우저 자신의 드래그를 받아 `Input.dispatchDragEvent`(`dragEnter`·`dragOver`·`drop`)로 놓는다. 스크립트가 이벤트를 만들거나 보내는 곳이 없다. `DOM.scrollIntoViewIfNeeded`의 JS 대체 경로를 없앴다.
  - `connect`: 사용자 브라우저의 다운로드 설정(`Browser.setDownloadBehavior`)을 바꾸지 않는다. 연결 세션의 `download list`·`wait --download`는 `action_failed`로 안내한다.
  - 엔진 지위 표시: `session open` 응답 `browser.detectable`(직접 띄운 브라우저만, 연결한 브라우저는 비움)과 텍스트 출력, `session.open` 도구 설명, MCP 안내문, `froloth-browser/README.md`의 "What sites can detect", `froloth-browser/docs/ARCHITECTURE.md`.
  - 계약: `schema-v1.json`을 다시 만들었다(새 메서드 `console.capture`, `page.eval`·`page.wait`의 `world` 인자, 설명 문장). 메서드는 끝에만 더했다.
- [x] 단위: `CDPFootprintTests`(브라우저 없이 `ScriptedTransport`로 보낸 CDP 명령을 기록): 기본 attach와 `eval`에 `Runtime.enable`·`Page.addScriptToEvaluateOnNewDocument`·`Runtime.addBinding`이 없고, 모든 `Runtime.evaluate`에 격리 월드 `contextId`가 있다. `world: .main`만 `contextId` 없이 보내고 응답에 `main`이 나온다. `console capture`를 켤 때만 `Runtime.enable`, 끌 때 `Runtime.disable`을 보낸다. 바뀐 계약에 맞춰 기존 테스트를 고쳤다(console 테스트는 수집을 켬, 페이지 함수 `eval`은 메인 월드, connect 기대값에서 `Browser.setDownloadBehavior` 제거).
- [x] 검사: 하위 패키지 `swiftlint lint --strict` 위반 0개, Swift 경고 0개. `swift test` 705개(Chrome 없이 도는 스위트 555개, `ABChromiumTests` 80개, `ABEndToEndTests` 70개).
  - 불안정한 PTY 터미널 E2E 두 개(`aPersonAtTheTUISignsInAndTheSecretIsNeverEchoed`, `aPersonSignsInThroughHalfBlocksAndTheSecretIsNeverEchoed`)의 원인은 BH-7.2가 아니다. BH-7.2 이전 `main`(`7d6dcd9`)에 같은 진단만 더한 기준선도 같은 조건의 전체 실행 5번 중 1번 두 테스트가 함께 실패했다. BH-7.2 브랜치는 5번 중 4번 통과했고, 실패한 1번은 부하 평균 40에서 페이지 명령이 12초·32초 제한을 넘긴 과부하 실행으로, 관련 없는 테스트 수십 개가 함께 실패했다.
  - 원인 1: 데몬이 연결 하나를 받다가 `NIOFcntlFailedError`(macOS에서 이미 닫힌 소켓에 `fcntl`이 `EINVAL`을 돌려주는 경우, apple/swift-nio#1030)를 받으면 연결을 받는 반복이 끝나고 데몬 전체가 종료됐다. 기준선 실행의 데몬 기록에 `accept loop ended: NIOFcntlFailedError()` 다음 `shutting down`이 남았고, 테스트는 종료 뒤 `session_not_found`로 실패했다. 수정: `FramedChannels.listen`이 이 오류를 연결 하나의 실패로 보고 버리는 핸들러를 서버 채널에 둔다. 새 테스트 `ListenerTests`는 이 오류를 넣은 뒤에도 다음 연결을 받는지 확인하며, 수정 없이는 테스트 프로세스가 `Deinited NIOAsyncWriter without calling finish()`로 멈춘다.
  - 원인 2: 픽셀 입력 모드에서 보낸 마지막 키의 응답이 Esc 뒤에 도착해 "left pixel insert mode" 상태 줄을 "human typed 1 chars into the page [redacted]"로 덮었다. 기준선 실행의 진단 보고서에서 키 18개가 모두 적용되고 입력 모드가 닫힌 화면을 확인했다. 수정: 입력 모드에서 보낸 키는 보낼 때 그 사실을 기록하고, 응답이 와도 상태 줄을 바꾸지 않는다(`finishHumanInput`). 단위 테스트를 더했다. 제한 시간은 늘리지 않았다.
  - 수정 뒤 같은 조건의 전체 실행 10번(부하 평균 37~55)이 모두 통과했다. 테스트 뒤 남은 테스트용 Chrome은 0개다. 루트 패키지 `swift test`는 30개 모두 통과했다.
- [x] 자동화 신호(2026-12-12, Chrome 159, 기본 headless와 임시 홈, 루프백 HTTP, 감시자 마감 300초·주 Chrome 2개 이하, 정리 뒤 Chrome·데몬·서버 0개): `signals.html`과, 같은 탐침에 `<select>` 드롭다운·`multiple` 목록 상자·`type="date"`·`draggable` 원본과 놓을 곳을 더하고 `drag*`·`drop` 이벤트도 세는 페이지(측정 때만 만든 사본으로, 저장소에는 넣지 않았다)를 쟀다. 모든 단계에서 SIGNALS는 1(`webdriver 1`)이었다. BH-7.1보다 늘지 않았다.

  | 단계 | SIGNALS | 내역 |
  | --- | --- | --- |
  | `session open` | - | 출력: `sites can tell this browser is automated: navigator.webdriver, HeadlessChrome user agent` |
  | `open`, `snapshot`, `click`, `fill`, `type` 뒤 | 1 | 모든 이벤트 `isTrusted: true`, 결과 `clicked with name "Ada Lovelace Jr"` |
  | 가린 버튼 `click` | 1 | `element is obscured by another element`로 전송 전 거부 |
  | `eval`(기본) | 1 | 응답 `"world":"isolated"`. `window.isolatedProbe = 1`을 써도 페이지 전역은 늘지 않았다(`addedGlobals 0`) |
  | `eval --main-world` | 1 | 응답 `"world":"main"` |
  | `console list`(수집 꺼짐) | - | 브라우저 로그(favicon 404)만 나오고, 수집이 꺼져 있다는 안내가 붙는다 |
  | `select` 드롭다운 | 1 | `focusin`, `keydown`, `input`, `change`, `keyup` 모두 신뢰됨. 값 `b` |
  | `select` 목록 상자 2개 | 1 | `mousedown`·`mouseup`·`input`·`change`·`click` 신뢰됨. 값 `ham,olive` |
  | `fill` 날짜 | 1 | `fill does not set date inputs …`로 거부 |
  | `drag` | 1 | `mousedown`, `dragstart`, `dragenter`, `dragover`, `drop`, `dragend`, `mouseup` 모두 신뢰됨. 결과 `dropped card trusted true` |
  | `wait --fn`(기본 격리 월드) | - | 통과 |

  - `cdpTraces`는 BH-7.1 때도 0이었으므로 이 수만으로는 `Runtime.enable`이 없다는 것을 보이지 못한다. 없다는 것은 `CDPFootprintTests`로 확인한다.
  - 측정하지 않은 것: 창을 띄운(headed) 실행, 사용자 Chrome에 붙는 `connect`, 교차 프로세스 iframe 사이의 드래그(가로챔 없이 포인터만 움직인다), `console capture on` 상태의 신호 수.
  - 확인하지 못한 가정: 다른 옵션 라벨이 같은 글자로 시작하면 type-ahead가 그 옵션에서 멈출 수 있다. 그때는 선택 뒤 확인에서 `action_failed`로 끝난다.

### BH-7.3 데몬 합치기

- [x] 변경: `browserctl daemon` 하나가 세션·프로필·엔진별 FIFO 대기열·사람/에이전트 제어 임대를 모두 소유한다. `froloth-browserd`와 `froloth-browser/Package.swift`를 없애고, 엔진 타깃은 루트 패키지가 `froloth-browser/Sources`에서 빌드한다.
  - 연결: BrowserKit의 accept 반복이 첫 줄을 엿보고(`MSG_PEEK`), `"jsonrpc"` 키가 있는 연결을 `DaemonExtension`(`HubDaemon` 타깃의 `AutomatedChromeExtension`)에 넘긴다. 확장은 그 소켓을 NIO로 받아(`ClientBootstrap.withConnectedSocket`) 기존 JSON-RPC 라우터로 처리한다. BrowserKit은 NIO를 모른다.
  - 잠금·소켓: `<home>/daemon.lock`(flock)과 `<home>/daemon.sock` 하나씩. 홈은 `BROWSERHUB_HOME`, 기본은 `~/Library/Application Support/BrowserHub`.
  - 쓰기 차례: 자동 Chrome의 변경 명령은 BrowserKit `QueueCoordination`의 `browser:automated_chrome/<session>` 자원을 잡고 실행한다. 호출자는 연결의 상대 pid(`LOCAL_PEERPID`)와 `hello`의 `agent`·`agentSession`·`project`로 정한다. 15초 안에 차례가 오지 않으면 새 오류 코드 `busy`(종료 코드 8, 다시 시도 가능)를 돌려준다. 제어 임대·사람 입력·`daemon.stop`·`download.wait`는 대기열을 거치지 않는다.
  - 수명: 데몬은 세션이 하나도 없고 연결도 없을 때 60초 뒤 끝난다(`BROWSERHUB_DAEMON_IDLE_SECONDS`). 세션 유휴 종료는 30분 그대로다(`BROWSERHUB_SESSION_IDLE_SECONDS`). SIGTERM·SIGINT·`daemon.stop`은 세션을 닫고 끝난다.
  - 데이터: 처음 실행할 때 예전 홈(`~/Library/Application Support/froloth-browser`)의 이름 있는 프로필 중 새 홈에 없는 것만 복사한다. 예전 폴더는 남긴다. 기본 홈을 쓸 때만 복사한다. `BROWSERHUB_HOME`으로 정한 홈(테스트, 두 번째 설정)은 사용자의 프로필·쿠키를 가져오지 않는다. 예전 `froloth-browserd`가 아직 돌고 있으면(`run/daemon.instance.lock`이 잡혀 있으면) 복사하지 않고, 그 프로필로 세션을 시작할 때 예전 데몬을 멈추라는 `profile_in_use` 오류를 낸다.
  - 예전 이름: `FROLOTH_BROWSER_HOME`, `FROLOTH_BROWSER_SOCKET`, `FROLOTH_BROWSER_DAEMON_IDLE_SECONDS`, `FROLOTH_BROWSER_SESSION_IDLE_SECONDS`가 설정돼 있으면 무엇으로 바꾸라는 `invalid_arguments` 오류로 끝난다. 별칭은 없다.
  - `schema-v1.json`: `busy` 오류 코드와 `hello`의 선택 인자 3개를 끝에 더했다(덧붙이기만).
  - 미룬 것: `ABChromium`이 BrowserKit `BrowserEngine`·`CDPTransport`를 따르게 하는 어댑터. 엔진을 `browser` 도구 계약에 드러내는 BH-7.4에서 한다.
- [x] 단위: `MCPCoordinationTests`, FrolothBrowser 데몬 테스트(`MCPDaemonIntegrationTests`는 같은 프로세스 안의 `Daemon.run`으로), 새 `HubDaemonTests`(JSON-RPC 연결만 가로챈다, 소켓에서 상대 pid를 읽는다, 두 번째 세션은 기다리다 `busy`로 끝난다), 새 `ProfileMigrationTests`(없는 프로필만 복사하고 예전 폴더를 남긴다, 예전 데몬이 잡은 홈은 안내와 함께 거절한다). 경고 0개.
- [x] 실제: `scripts/mcp-sessions-check.py`, FrolothBrowser E2E 스위트와 `ABChromiumTests`를 `browserctl daemon`으로 실행. 정리 뒤 Chrome·데몬 0개.
  - 전체 `swift test`: 테스트 742개 통과. 그중 E2E 70개, `ABChromiumTests` 80개는 headless Chrome·`ab-fake-browser`와 실제 `browserctl daemon`으로 돈다. 정리 뒤 headless Chrome·데몬 0개.
  - 실제 데몬 검사 19개 통과(가짜 사용자 홈: `CFFIXED_USER_HOME`, 브라우저는 `ab-fake-browser`). 확인한 것: 예전 변수 오류(종료 코드 2), 예전 데몬이 잡은 홈의 프로필 거절(`profile_in_use`, 종료 코드 8), 잠금이 풀린 뒤 복사와 예전 폴더 유지, 같은 소켓에서 `browserctl status`와 `froloth-browser daemon status`, 세션이 있는 동안 유휴 종료 안 함, 마지막 세션을 닫은 뒤 유휴 종료와 소켓 삭제, SIGTERM 종료, `daemon stop`.
  - `scripts/mcp-sessions-check.py --bin <eyebuild로 만든 browserctl>`: 순서·안내·세션 강제 종료·데몬 강제 종료 시나리오 통과, 남은 Chrome·데몬 0개. 이 검사는 설치된 Google Chrome을 임시 프로필로 띄운다(BrowserKit `devtools` 엔진). `--bin`은 저장소 안에 `.build/`를 만들지 않으려고 더했다.
  - BH-3(`132cd39`)를 합친 뒤 다시 실행: 전체 `swift test` 802개(BH-3의 BrowserKit 90개 포함), `scripts/check-mcp-tools.py --bin …`(동작 20개·엔진 3개·1442바이트, mac-cu와 같다), `mcp-sessions-check.py`, 실제 데몬 검사 19개 모두 통과. 정리 뒤 Chrome·데몬 0개. `apple_events` 엔진의 실제 검사는 사용자 Chrome을 쓰므로 다시 돌리지 않았다(BrowserKit 경로는 합친 데몬에서 바뀌지 않았다).

### BH-7.4 명령·MCP를 `browserctl`로

소유자 결정(BH-7.4 설계 뒤): `browser` 동작 20개는 `browserctl browser <동작>` 아래로 옮기고, FrolothBrowser 명령 69개는 지금 이름 그대로 `browserctl` 최상위에 둔다(`browserctl click 3`처럼 섞어 쓰면 맞는 명령을 알려 주는 오류). 종료 코드는 두 체계를 그대로 둔다(`browser` 아래는 MCP 도구와 같은 결과, 최상위 명령은 2~10). `--batch`, `status`, `daemon`(인자 없으면 실행, `status`·`stop` 하위 명령)은 최상위에 남고, FrolothBrowser 쪽 `mcp`는 없앤다. 세션이 없으면 임시 headless 세션을 자동으로 연다. MCP는 `browser` 도구 하나로 줄이고 HAR·trace·녹화·대화상자·다운로드·사람 인계·프로필 지정은 CLI에서만 한다. TUI는 `browserctl tui`로 둔다. Chrome 경로 변수는 `BROWSERHUB_AUTOMATED_CHROME`이다.

#### BH-7.4a 엔진

- [x] 변경: BrowserKit에 `HostedEngine`(데몬 확장이 `browser` 도구에 더하는 엔진)을 두고, `HubDaemon`의 `AutomatedChromeEngine`이 BrowserKit `CDPEngine`을 자동 Chrome 세션의 활성 탭 위에서 돌린다(`CDPTransport` 어댑터, BH-7.3에서 미룸). 이동·탭·세션 닫기는 라우터 명령(`page.open`, `tab.*`, `session.close`)으로 보내 정책·임대·기록·관문 검사를 그대로 받는다. `click`·`fill`·`key`는 먼저 제어 임대를 확인하고, CDP 명령마다 세션 대기열에서 다시 확인하며, 끝나면 관문(CAPTCHA·사람 확인)을 검사한다. CDP 명령은 `CDPEngine`이 쓰는 9개만 허용하고, `Runtime.evaluate`는 격리 월드(`contextId`)가 있어야 한다. 대기열 자원은 `browser:automated_chrome/<session>`이고 데몬 공용 엔진 잠금 밖에서 돈다. 결과마다 사이트가 자동화를 알 수 있다는 줄을 붙인다.
- [x] 단위: `HubDaemonTests`(가짜 데몬으로 어댑터 11개), `BrowserKitTests`(`HostedEngines` 4개, 도구 정의), `scripts/check-mcp-tools.py`(mac-cu에 엔진 1개·`session` 1개만 더함, 228바이트 증가, 상한 256).
- [x] 실제(2026-12-12, `scripts/automated-chrome-live-check.py`, 임시 `BROWSERHUB_HOME`, 감시 스레드 마감 300초·메인 Chrome 1개): `automated_chrome`으로 `open`·`page`·`fill`·`click`·`js`·`quit`가 동작했고, 가려진 버튼 클릭은 입력 전에 거부됐다. 같은 탭에서 FrolothBrowser 명령(`snapshot`, `eval`)과 `browser` 도구 `js`를 번갈아 실행해 두 격리 월드가 함께 동작했다. FrolothBrowser 명령으로 탭을 바꾼 뒤에도 `js`가 새 탭의 월드를 다시 만들어 맞는 문서를 읽었다. 데몬을 거친 호출당 지연(20회, p50/최대): `page` 1.3/2.0 ms, `js` 0.5/1.8 ms, `click` 13.9/18.7 ms. 첫 `open`(데몬·Chrome·세션 시작)은 1706 ms. `signals.html` 신호는 1개(`navigator.webdriver`)로 이전 측정과 같다. `quit`와 데몬 종료 뒤 이 홈의 Chrome·데몬은 0개였다.

#### BH-7.4b 명령 이동

- [x] 변경: FrolothBrowser 명령을 `browserctl` 최상위로(`AutomatedChromeCLI` 라이브러리 타깃), `browser` 동작을 `browserctl browser` 아래로 옮기고, `froloth-browser` 실행 파일과 FrolothBrowser 쪽 `mcp` 명령을 없앴다. 호환 기간은 없다: 이름 분기, `--tools froloth-v1`, 환경 변수 별칭을 만들지 않는다. `FROLOTH_BROWSER_*` 변수 7개는 `BROWSERHUB_*`로 바꿨고(Chrome 경로는 `BROWSERHUB_AUTOMATED_CHROME`), 예전 이름은 바꿀 이름을 알려 주는 오류로 끝난다. `browser` 도구 경로는 데몬을 띄우기 전에 이 오류를 낸다. 말 나눔은 BrowserKit `CommandLineRoute` 순수 함수가 한다: `--batch`와 앞에 오는 `--engine`·`--browser`는 `browser` 도구로 가므로 스크립트 3개의 호출은 바뀌지 않는다. `browserctl tabs`처럼 `browser` 동작을 최상위에 쓰거나 `browserctl click 3`처럼 번호를 쓰면 종료 코드 2, `browserctl browser click @e3`처럼 참조를 쓰면 64로 맞는 호출을 알려 준다. README·`--help`에 종료 코드 두 체계를 표로 적었다. `browserctl schema`는 고정된 v1 바이트를 지키려고 없어진 `froloth-browser mcp`의 도구 목록(`mcpTools`)을 그대로 내보낸다. 이 때문에 `ABMCP`는 라이브러리로 남는다. HAR `creator`와 기본 에이전트 이름은 `browserctl`이다.
- [x] 단위: `SchemaFreezeTests`, 예전 변수 오류(`CoreValueTests`, `HubDaemonTests`), 섞어 쓴 명령의 안내 오류와 스크립트 3개(`apple-events-live-check`, `compare-mac-cu`, `agent-registration-check`)의 인자 해석(`CommandLineRouteTests`).
- [x] 실제(2026-12-12): 전체 `swift test`가 통과했다. E2E 80개(19묶음)는 `browserctl` 하네스로 headless Chrome에서 건너뛴 것 없이 돌았다. 없어진 MCP 도구(`control_humanInput`, `page_screencast`)를 쓰던 E2E는 데몬 JSON-RPC를 직접 부른다. `check-mcp-tools.py`, `mcp-sessions-check.py`(정리 뒤 Chrome·데몬 0)도 통과했다. `automated-chrome-live-check.py`를 `--automated-cli browserctl`로 다시 돌려 BH-7.4a와 같은 결과를 얻었다: 두 격리 월드 공존, 탭 전환 뒤 월드 재생성, 호출당 p50 `page` 1.2 ms·`js` 0.5 ms·`click` 14.0 ms, 신호 1개(`navigator.webdriver`), 남은 프로세스 0.

### BH-7.5 TUI 타깃과 FrolothBrowser MCP 잔재

범위(2026-12-12): BH-7.4b에서 `browserctl tui`가 됐으므로, 이 단계는 TUI 의존을 확인하고 FrolothBrowser MCP의 남은 코드를 지운다. `froloth-browser/` 폴더를 루트 패키지 구조(`Sources/`, `Tests/`, `docs/`, `scripts/`)로 옮기는 일은 파일 379개와 lint·순수성 테스트의 경로 계산을 바꾸므로 BH-7.5b로 나눈다.

- [x] 변경: TerminalUI는 URL과 태그(`from: "0.2.2"`, 현재 최신 태그)로 의존하고, 로컬 개발만 `TERMINAL_UI_PATH`를 쓴다. 저장소에 경로는 없다. 소유자 결정(2026-12-12)으로 `ABMCP`와 `ABMCPTests`를 지우고 스키마를 v2로 올렸다. `Tests/Fixtures/schema-v2.json`은 v1에서 다음만 다르다: 최상위 `mcpTools`(도구 71개)와 명령마다 있던 `mcpTool`이 빠졌고, `schemaVersion`이 2다. 명령 73개와 인자, 종료 코드, 오류 코드, envelope(`"v": 1`), `protocolVersion`은 그대로다. 호환 기간이 없으므로 `schema-v1.json`은 지웠다. 과거 기록 문서(ADR 0007·0008, `BROWSERHUB-INTEGRATION-INVENTORY.md`, `CHROME-PARITY-GAPS.md`, 이 문서의 BH-7.2·7.3 항목)는 당시 상태를 적은 것이라 고치지 않았다.
- [x] 간헐 실패 원인: `ProfileMigrationTests.aProfileHeldByARunningRetiredDaemonIsRefusedWithAHint`는 옛 데몬 잠금을 테스트 프로세스 안에서 잡았다가 놓고 곧바로 다시 확인했다. 같은 프로세스의 `ProcessSpawnerTests`가 자식을 띄우는 동안 macOS는 부모의 기술자 표를 자식에 복사하고 exec 때 `O_CLOEXEC` 기술자를 닫으므로, 그 사이에는 닫은 `flock`이 잠깐 살아 있다. C 실험에서 4개 스레드가 `posix_spawn`을 반복하는 동안 잠금을 놓고 바로 다시 잡으면 50000번 중 705~814번 실패했다(spawn이 없으면 0번). 테스트는 이제 잠금을 자식 프로세스(`/bin/sleep`, 옛 데몬 역할)에 넘기고 그 프로세스가 끝난 뒤 확인한다. `ABDaemonTests` 반복 실행: 고치기 전 80번 중 6번 실패, 고친 뒤 60번 중 0번. 제품 코드는 잠금을 열거나 시도하지 못한 경우(`open` 실패 등)를 "옛 데몬이 돈다"로 잘못 보고하던 것을 따로 보고하고, 거부 오류의 `details.copy`에 복사 로그를 담는다.
- [x] 단위: `ABTUITests`, PTY E2E(`StandaloneTUIEndToEndTests`, `TakeoverAndTUIEndToEndTests`), `SchemaFreezeTests`(v2), `ProfileMigrationTests`.

### BH-7.5b `froloth-browser/` 폴더를 루트 구조로

- [x] 변경: `froloth-browser/Sources/*`와 `Tests/*`를 루트 `Sources/`·`Tests/`로 옮겼다(고정 파일 4개는 `Tests/Fixtures`에 합쳤다. 겹치는 이름은 없었다). `Package.swift`의 엔진 타깃은 기본 경로를 쓰므로 `path:`를 지웠다. 문서(`ARCHITECTURE.md`, `VISION.md`, `adr/`, 조사 문서 2개, 엔진 README)는 `docs/automated-chrome/`로, 스크립트 2개는 루트 `scripts/`로 옮기고 경로 계산을 고쳤다(`package-release.sh`는 `docs/automated-chrome/README.md`를 묶는다). TUI 디자인 자료(`.design-env`, `DESIGN.md`, `PRODUCT.md`, `docs/design` 초안)는 design-workbench 프로젝트 하나로 `docs/automated-chrome/tui-design/`에 모았고, 스킬은 루트 `.agents/skills/froloth-browser-design/`로 옮겨 경로를 고쳤다(`design-workbench sync-check --project docs/automated-chrome/tui-design` 통과). `LICENSE`(루트와 같은 내용)와 `CLAUDE.md`(`@AGENTS.md`뿐)는 지우고, 엔진 `AGENTS.md`는 루트 `AGENTS.md`의 "Automated Chrome engine" 절로, `.gitignore`는 루트 것으로 합쳤다. `froloth-browser/` 폴더는 없어졌다.
- [x] lint 범위: 루트 `.swiftlint.yml`은 `Sources`·`Tests`에서 BrowserKit(`Sources/BrowserKit`, `Sources/browserctl`, `Tests/BrowserKitTests`, Swift 5 모드)과 `HubDaemon`·`HubDaemonTests`를 뺀다. 옮기기 전 lint 파일 329개와 같은 329개다. `HubDaemon`·`HubDaemonTests`는 BH-7.3 이후 루트에서 `--config froloth-browser/.swiftlint.yml Sources/HubDaemon Tests/HubDaemonTests`로 검사했다고 여겼으나, 그 명령은 설정 폴더 밖 경로라 "No lintable files found"로 아무 파일도 검사하지 않았다(`--quiet`가 이 줄을 숨겼다). 지금 규칙으로 31개 위반이 있다(`async_without_await`, `unneeded_throws_rethrows`, 줄 길이 등). 고치는 일은 이 PR 밖이다. `PurityTests`의 금지 표식 검사는 루트 `Package.swift`와 BrowserKit을 뺀 `Sources`·`Tests`의 모든 폴더(`HubDaemon` 포함)를 본다.
- [x] 단위(2026-12-12): 전체 `swift test` 807개·148개 스위트 통과, 건너뜀 0개, Swift 경고 0개. 옮기기 전(BH-7.5 마지막 전체 실행)과 실행 묶음 9개의 수가 모두 같다(15/2, 99/16, 213/27, 70/14, 70/20, 61/14, 172/32, 80/19, 27/4). strict lint 329개 파일 위반 0개, `check-mcp-tools.py` PASS(228바이트 추가, 한도 256), 테스트 뒤 남은 headless Chrome 0개. 두 스크립트는 `bash -n`만 확인했다(릴리스는 하지 않는다).

### BH-7.5c `HubDaemon` strict lint

- [x] 변경: BH-7.5b에서 찾은 `HubDaemon`·`HubDaemonTests` 위반 31개를 규칙 완화나 억제 없이 고치고 `.swiftlint.yml`의 두 폴더 제외를 지웠다. 동작은 바꾸지 않았다. `QueueTurns.give`·`giveAll`은 기다리지 않으므로 동기 함수로 `WriteTurns`의 async 요구를 채운다(호출은 그대로 프로토콜로 `await`한다). 나머지는 가려진 이름 바꾸기(캡처 목록 포함), 줄 바꿈, `catch where` 조건을 미리 계산한 값으로 옮기기, 테스트용 가짜 백엔드의 쓰지 않는 `async`·`throws`·인자 이름 정리다.
- [x] 회귀 방지: `SwiftLintTests.strictSwiftLintCoversEveryFolderButBrowserKit`는 swiftlint가 보고한 검사 파일 수가 BrowserKit 폴더를 뺀 `Sources`·`Tests`의 Swift 파일 수와 같은지 본다. 예전 제외를 되돌리면 "expected 335, 329 files"로 실패하는 것을 확인했다.
- [x] 단위(2026-12-12): 고치기 전 `HubDaemonTests` 15개 통과를 먼저 확인하고 고친 뒤 같은 15개가 통과했다. 전체 `swift test` 808개·148개 스위트 통과(BH-7.5b의 807개에 새 lint 범위 테스트 1개, `ABEndToEndTests` 묶음 70→71), 건너뜀 0개, Swift 경고 0개. strict lint 335개 파일(BH-7.5b의 329개와 `HubDaemon` 4개·`HubDaemonTests` 2개) 위반 0개. `check-mcp-tools.py` PASS(228바이트 추가, 한도 256). `mcp-sessions-check.py` 순서·충돌·데몬 종료 시나리오 통과, 남은 Chrome·데몬 0개. `automated-chrome-live-check.py --runs 10` PASS(신호는 `navigator.webdriver`뿐). 테스트 뒤 남은 headless Chrome 0개.

### BH-7.6 외부 의존 제거 — 삭제됨(소유자 결정, 2026-12-12)

Apple이 내는 Swift 패키지(SwiftNIO, Swift Argument Parser)는 외부 의존이 아니므로 없애지 않는다. 다른 문서의 참조가 깨지지 않게 번호는 다시 매기지 않는다.

### BH-7.7 FrolothBrowser 정리

- [ ] 변경. BrowserHub(`browserctl`)를 릴리스하고 소유자 결정에 따라 이전 FrolothBrowser GitHub 저장소를 삭제한다.
- [ ] 검증. GitHub 저장소 삭제를 확인하고, Froloth 저장소가 이전 체크아웃 경로에 의존하지 않는지와 릴리스한 `browserctl`이 동작하는지 확인한다.
