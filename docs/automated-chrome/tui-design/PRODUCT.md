# FrolothBrowser TUI — Product Specification

> Compiled by `design-workbench` on 2026-12-08T11:14:22.508Z.

## 30-Second Value Proposition
기사·기술 문서를 열자마자 잡음 없이 본문부터 읽고, 필요할 때 인라인 폼 위젯과 고정 슬롯 이미지를 문맥 이탈 없이 다루는 정밀 계측기 감각의 터미널 브라우저

## Target Audience & Platforms
- **Audience**: 터미널 중심 시니어 엔지니어, CLI/SSH 환경 개발자, 에이전트 세션 오퍼레이터
- **Platforms**: web, apple
- **Slug**: `froloth-browser`

## Everyday Feel References
- 정밀 계측기·관제 콘솔처럼 눈금이 또렷하고 정보 밀도가 높으며 강조색은 활성 신호 한 가지만 사용
- w3m/ELinks의 인라인 폼 조작성(select·radio·checkbox·textarea)을 화면 전체 덮개 없이 본문 문맥 안에서 구현
- webu/Offpunk의 본문 집중 읽기(내비게이션·목차 1줄 접힘 및 main 랜드마크 점프)
- Carboxyl/Chawan의 하이브리드 Reader 인라인 이미지(고정 높이 슬롯 예약으로 CLS 0줄 + Kitty/HalfBlock/Text 폴백)

## Non-Negotiable Product Constraints
- 박스 안에 박스가 겹치는 과한 테두리 중첩 금지 — 단일 헤어라인 구분선과 여백 위계 사용
- 인라인 이미지 로딩·전환 시 읽던 본문 줄이 밀리거나 깜빡이는 현상(CLS) 금지 — 고정 행 슬롯 선예약
- 링크·상태 배지의 알록달록한 다색 남용 금지 — 본문 가독성 우선, 활성 신호색 1종만 집중
- 드롭다운(select)과 다중 줄 편집기(textarea)가 화면 전체를 덮어 현재 본문 문맥을 가리지 않을 것
- 80x24 좁은 터미널과 132x38 넓은 터미널, 한국어/영어 혼용 긴 문자열에서도 잘림 없이 동작

## Real Domain Copy & Stress Cases
- **Primary Action**: 본문 집중 전환 (m)
- **Secondary Action**: 인라인 이미지 토글 (I)
- **Navigation**: Reader · Semantic · Pixel · Action log
- **Long String Stress Test**: `https://ko.wikipedia.org/wiki/웹_브라우저#역사 — 웹 브라우저 (영어 [e57]: web browser), 인터넷 브라우저 (영어 [e58]: internet browser) 또는 웹 탐색기`
- **Empty State**: the page has no content yet · r reads it again — 접근성 스냅샷이 아직 도착하지 않았습니다. r 키로 다시 읽거나 :open <url> 명령으로 문서를 여세요.
- **Error State**: action_failed: cannot close the last tab in a session — 세션의 마지막 탭은 닫을 수 없습니다. 새 탭을 연 뒤 닫거나 q 키로 TUI를 종료하세요.
