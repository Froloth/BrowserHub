# BrowserHub glossary · 프로젝트 표준 용어

Use these names in plans, reviews, tests, issues and user-facing explanations. Preserve literal command names, schema keys and wire values in code and compatibility notes. A term names a concept. Only the [capability ledger](CAPABILITY_LEDGER.md) records evidence of support.

The [agent browser plan](AGENT_BROWSER_PLAN.md) describes the target. The [migration plan](MIGRATION_PLAN.md) governs the current release. External projects below illustrate terminology. The [dependency policy](../AGENTS.md) still applies.

## Product scope · 제품 범위

| English | 한국어 | How we use the term |
| --- | --- | --- |
| Agent-first, multi-engine browser | 에이전트 중심 다중 엔진 브라우저 | BrowserHub's design goal. The agent normally drives a browser session. A person can inspect it in a terminal, take control, then return it. Each session uses one backend. |
| Agentic browser | 에이전트형 브라우저 | A browser in which an agent carries out a user's task across steps. The agent may run outside BrowserHub. |
| Browser automation | 브라우저 자동화 | Programmatic operations on the browser, such as opening a tab or selecting an element. |
| Embedded browser | 내장 브라우저 | A browser component hosted in an application. A separate process controlled over a protocol is another possible architecture. |
| Extension-free | 확장 프로그램 불필요 | The workflow runs without installing or enabling a browser extension. Specify separately whether it requires an installed browser or an external process. |
| Feature parity | 기능 동등성 | Equivalent observable outcomes for named tasks against a stated baseline, including refusals, recovery and retained state. Always name the baseline and the task. |

## Twelve core terms · 핵심 용어 12개

| English | 한국어 | Meaning and application |
| --- | --- | --- |
| Browser embedding | 브라우저 내장 | Hosting web content and browser integration inside the application. [CEF](https://github.com/chromiumembedded/cef) illustrates embedding Chromium. BrowserHub has not adopted CEF. |
| Rendering engine | 렌더링 엔진 | The component that lays out and renders a document. [Blink](https://www.chromium.org/blink/) is used by Chromium. [WebKit](https://webkit.org/) is the browser engine used by Safari and other apps. |
| Browser context | 브라우저 컨텍스트 | A boundary for web state such as cookies and local storage, in the [Playwright sense](https://playwright.dev/docs/browser-contexts). Multiple tabs may share one. Document what the implementation actually isolates. |
| Headless browser | 헤드리스 브라우저 | A browser that runs without visible browser windows. [Headless](https://developer.chrome.com/docs/automation-and-testing/headless) describes presentation. It implies no guarantee about storage, isolation or site compatibility. |
| Chrome DevTools Protocol (CDP) | 크롬 개발자 도구 프로토콜 | A command and event protocol for [controlling Chromium-based browsers](https://playwright.dev/docs/api/class-browsertype). A Chromium backend may use it internally. |
| WebDriver BiDi | 양방향 웹드라이버 프로토콜 | The [W3C bidirectional WebDriver protocol](https://www.w3.org/TR/webdriver-bidi/) for remote browser control. A candidate interface whose operations must be verified per runtime. |
| WKWebView | 웹킷 웹 뷰 | [Apple's view](https://developer.apple.com/videos/play/wwdc2020/10188/) for displaying interactive web content in an app. A candidate for the WebKit backend. Safari automation alone does not exercise this view. |
| Semantic locator | 의미 기반 요소 탐색자 | A query such as “button named Pay” using [role and accessible name](https://playwright.dev/docs/locators). Resolve it against the current document and report ambiguity before acting. |
| Auto-waiting | 조건 충족 자동 대기 | [Wait for a target](https://playwright.dev/docs/locators) to become actionable within a deadline. A wait for readiness does not authorize repeating an input whose effect is unknown. |
| Model Context Protocol (MCP) | 모델 컨텍스트 프로토콜 | A protocol by which a client [discovers and invokes tools](https://modelcontextprotocol.io/specification/2025-06-18/server/tools). BrowserHub serves the `browser` tool via `browserctl mcp` over standard input and output. |
| Human-in-the-loop | 사람의 개입 | A person decides, [approves or denies](https://modelcontextprotocol.io/specification/2025-06-18/server/tools), or completes a sensitive step. An approval can occur without transferring browser control. |
| Control handoff | 제어권 인계 | Transfer of the right to act in a session. The automated Chrome [control lease](../Sources/ABCore/ControlLease.swift) tracks the owner during takeover and handback. |

## Backends and current routes · 백엔드와 현재 실행 경로

A **backend** (백엔드) implements operations against a browser runtime. An **adapter** (어댑터) translates between its native operations and the BrowserHub contract. A **protocol** (프로토콜) defines how participants communicate. Keep all three separate when reporting a failure.

| Name | Meaning |
| --- | --- |
| Chromium backend · 크로미움 백엔드 | Target implementation using Chromium, which includes Blink and the [V8 JavaScript engine](https://v8.dev/). Specify the actual distribution and launch mode in each result. |
| WebKit backend · 웹킷 백엔드 | Target implementation using WebKit, which includes WebCore and [JavaScriptCore](https://docs.webkit.org/Deep%20Dive/JSC/JavaScriptCore.html). Check WebKit capabilities independently of Safari's product features. |
| `engine` · 실행 경로 | Existing [MCP selector](../Sources/BrowserKit/MCP.swift). Its four values mix access methods, ownership and launch modes. Keep those values literal when describing current behavior. |
| `apple_events` | Uses Apple Events to drive an existing browser such as Safari or Chrome. |
| `extension` | Uses the BrowserHub Chrome extension and a native messaging host to access a Chrome profile. |
| `devtools` | Controls a separate Chrome started by BrowserHub with its own profile. |
| `automated_chrome` | Uses the daemon's [automated Chrome sessions](automated-chrome/README.md). The MCP `session` argument currently selects a named session on this route. |

## Identity, control and lifetime · 식별과 제어권

| English | 한국어 | What it identifies |
| --- | --- | --- |
| Persistent profile | 영속 프로필 | A named store for data that may outlive a browser process. Specify which data survives restart. A profile does not guarantee a valid login. |
| Browser session | 브라우저 세션 | A live unit of browser work with a backend, tabs and control state. Reopening a profile does not restore every in-memory change. |
| Client session | 클라이언트 세션 | The calling party identified for [coordination](../Sources/BrowserKit/Coordination.swift). Several clients can address one browser session. Keep client counts separate from browser session and tab counts. |
| Browsing context | 탐색 컨텍스트 | The [HTML environment](https://html.spec.whatwg.org/multipage/document-sequences.html) in which documents are presented, such as a tab or an embedded frame. Distinguish this from browser context, the storage boundary. |
| Process, daemon, IPC | 프로세스, 데몬, 프로세스 간 통신 | The operating system runs processes. The [daemon](../Sources/BrowserKit/Daemon.swift) coordinates clients over local IPC. A process ID is only meaningful for that process lifetime. |
| CLI, TUI | 명령줄 인터페이스, 터미널 사용자 인터페이스 | CLI commands perform individual operations. The interactive TUI lets a person watch and control a session. Both are clients. |
| Attach, detach, reattach | 접속, 분리, 재접속 | Join, leave or rejoin a live session. These are design terms. They do not grant input rights or imply three existing commands. |
| Ownership, control lease | 제어권 소유, 제어권 임대 | Ownership identifies who can act. A lease records the grant and the conditions for releasing it. A queued writer has no grant yet. |
| Takeover, handback | 제어권 인수, 제어권 반환 | In [automated Chrome](automated-chrome/README.md#security-and-human-takeover), a person can take control and later return it. A headed relaunch can lose live document state. Check the page again after handback. |
| FIFO write queue | 선입선출 쓰기 대기열 | Orders waiting operations for a resource. Count pending writes separately from the current holder. |

## Capability vocabulary · 기능 분류

Use these labels to describe the outcome being measured. Record backend, mode, surface, conditions and observed result in the [ledger](CAPABILITY_LEDGER.md).

| Area | Terms and distinctions |
| --- | --- |
| Navigation · 탐색 | **Navigation** loads a destination. **History** records navigation entries. A **redirect** changes the destination during navigation. |
| Views · 페이지 표시 | **Window**, **tab** and **frame** identify a window, a top-level page container and a nested page. **Headed** means a visible browser window. A pixel view in a terminal may still use a headless browser. |
| Observation · 관찰 | **DOM** is the document object model. The **accessibility tree** exposes accessible objects and their roles. A **semantic snapshot** is a point-in-time representation for an agent. Revalidate element references after changes. |
| Input · 입력 | **Keyboard**, **pointer**, **drag and drop** and **IME** cover keystrokes, pointing, drag gestures and text composition. Test composition separately from inserting a finished string. |
| Storage · 저장소 | A **cookie jar** stores cookies. **Web Storage** covers local and session storage. Test clearing and retaining each separately. |
| Identity · 인증과 인가 | **WebAuthn** is a public-key authentication API. A **passkey** is a sign-in credential. **OAuth** delegates authorization. **MFA** requires multiple factors. Keep user secrets out of agent output. |
| Files · 파일 | **Upload**, **download** and **file picker** respectively send, receive and select files. Verify the actual file and user choice. |
| Media · 미디어 | **WebRTC** covers real-time communication, **Picture-in-Picture** presents media separately and **DRM** governs protected content. Record platform and licensing limits. |
| Network · 네트워크 | **HTTP** exchanges requests and responses. **WebSocket** provides a persistent two-way channel. A **service worker** can mediate requests and serve cached content. |
| Boundaries · 보호 경계 | A **sandbox** restricts process access, **origin isolation** separates origins, and a **permission** governs access to a resource. Test denial as well as grant. |
| Documents · 문서 | **PDF viewer**, **print** and **reader mode** cover document viewing, print output and a reading-oriented page representation. |
| Browser data · 브라우저 데이터 | **Bookmark**, browsing **history** and **autofill** concern saved destinations, previous visits and filling stored data. Test persistence and deletion independently. |
| Compatibility · 호환성 | A **capability** is a specific operation available under stated conditions. **Capability detection** checks availability at runtime. **Feature parity** requires observed results against a baseline. |

When adding a term, document its English name, Korean equivalent and how to distinguish it from its nearest alternative. Link the relevant contract or evidence. A glossary edit alone never changes a command, a schema or the release sequence.
