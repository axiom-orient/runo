# Runo UI — ANALYSIS

## 현재 경계 · 2026-12-03

`RunoPresentation`은 Sendable 표시 값, `RunoUI`는 기존 SwiftUI renderer와 style을 제공한다. 두 product는 domain/provider를 호출하지 않는다. `UI/Integration`의 선택형 `RunoUIIntegration`만 실제 Manager·provider·Account를 연결한다. 앱 전용 façade나 두 번째 Agent/계정/설정 저장소를 추가하지 않는다.

| concern | authority | UI 책임 |
| --- | --- | --- |
| 실행·승인·미확정 효과 | Agent / AgentManager | snapshot 표시, 원래 approval ID로 승인·거절, 명시적 취소·결과 확인 |
| SOUL·USER·MEMORY·response | AgentManager 파일 | 편집 draft, 저장·재조회, 실패 입력 보존 |
| Skill·secret | SkillLibrary | 선택·가져오기·보호된 입력·범위가 명확한 삭제 |
| 계정 PKCE·callback·token·drain | ChatGPTAccountSession | 전송 동의·실제 인증 페이지·시도별 취소·연결 상태 |
| readiness·모델 목록·I/O | 등록된 concrete provider | 실제 상태 표시, 명시적 모델 조회·선택 |
| 앱 문서·revision·OS 권한·scene | 외부 소비 앱 | 허용된 원문을 값으로 전달, 도구는 host에서 revision 재검사 |

## 공개 흐름

`AgentUIController`를 외부 앱의 scene 수명 동안 유지하고 `RunoView(controller:)`를 넣는다. 기본 화면은 AI 채팅이며 문서 제목이나 샘플 도메인을 사용하지 않는다. 실제 사용자/AI 메시지와 후속 대화를 표시한다. 준비된 AI는 메시지 한 번으로 답한다. 준비 불가면 같은 채팅에서 요청을 유지한 채 연결한다. 외부 전송을 명시하고 Account 완료·provider readiness·선택 저장 readback 뒤에만 원격 사용을 확정한다. iOS 인증 페이지는 모달 Safari이며 별도 로그인/비밀번호 UI를 만들지 않는다.

설정 개요는 처리 위치 장면·예시 답변/간결·자세하게·연결한 기능이다. 대화 기록은 채팅에서 별도로 연다. 상세는 같은 면에서 한 번만 전환한다. `AgentUISettingsView`는 앱의 기존 설정 scene에서도 사용할 수 있다. 답변 길이는 USER.md의 보통 지침이며 현재 실행의 고정 설정을 바꾸지 않는다. 예시 답변과 실제 결과는 구분한다.

기본 채팅은 context 없이 사용한다. 자료를 첨부할 때만 ID/revision/title을 durable session metadata와 모델 입력에 넣으며, 화면에는 입력한 메시지를 표시한다. 설정 복귀와 앱 재실행은 원래 대화·승인·결과를 복원한다. 첨부가 바뀌면 이전 작업의 승인을 막고 완료된 결과의 다음 요청은 새 세션으로 시작한다. 미확정 model/tool 결과는 확인 전 재실행하지 않는다. View의 disappearance/백그라운드로 실행 수명을 임의 종료하지 않는다.

## 검증

공개 product를 직접 의존하는 외부 앱: [RunoConsumer](../Qualification/RunoConsumer/README.md). 실제 Mac on-device inference와 controller/SQLite/승인 계약, iPhone 15의 실제 ChatGPT 대화·UI 조작·캡처는 [실행 보고서](../docs/verification/current/shared-chat-ui-20261203/REPORT.md)가 소유한다. 제어된 model 출력은 native inference/account 인증 증거가 아니다. 계정 인증은 사용자가 직접 완료했고 credential은 Account에 유지한다.

기존 value renderer 테스트·API는 유지한다. 현재 진입과 화면 계약은 [통합 README](Integration/README.md)에 있다.


## Surface와 활성 조건

| Surface·활성 조건 | Caller→Handler | Input·검증 | State/Effect owner | Output·Failure | 근거 |
| --- | --- | --- | --- | --- | --- |
| 값 기반 renderer / Apple SwiftUI | host→RunoUI | immutable presentation 값 | host authority, UI 표현 | 표시·intent callback | UI/Package.swift, Sources |
| 공통 채팅 / retained controller | RunoView→AgentUIController→Manager | 메시지·선택적 첨부 identity/revision·readiness | Agent/Manager, UI는 projection | 결과·원래 승인·오류·미확정 상태 | Integration/Sources, 실기기 report |
| 공통 설정 / 현재 Agent | SettingsView→Controller→Manager/SkillLibrary | 편집값·저장 readback·선택 전 import 비활성 | Manager 파일/SkillLibrary | 실제 값·실패 입력 보존 | ControllerStateTests |
| 계정 준비 / 명시적 동의 | ConnectionContent→providerActions→Account | 동일 Account·attempt ID·실제 완료 | Account/Network/Keychain | ready 또는 취소·실패 | 실기기 signout/reauth report |

## 기능 연결과 적용 범위

| 기능 | 연결 상태 | 계약 충족 상태 | 검증·적용 범위 | 근거 |
| --- | --- | --- | --- | --- |
| 채팅·대화 기록·설정·계정 공통 진입 | PUBLIC_LIBRARY | SATISFIED | 외부 Root product app build/실행 | API, RunoConsumer |
| 초안·설정·정확한 승인·복원 | CONNECTED | SATISFIED_SCOPED | controller 계약, 실기기 공통 UI 3 scenarios, 범용 두 턴·동일 세션·설정 복원 | current REPORT |
| 실제 계정·원격 생성 | CONNECTED | SATISFIED_SCOPED | iPhone 15의 한 계정·예제 요청·signOut/재인증 | 실기기 report |
| registered local 준비 | CONNECTED | PASS_CONTRACT | callback/readiness/취소 연결. 실제 다운로드·모든 backend는 별도 | ControllerStateTests |
| Skill import·선택 | CONNECTED | PASS_CONTRACT | 실제 설치 후 선택 전/후 model request catalog. native picker 전 경우는 미인증 | generic-chat-final-tests.log |
| dark·큰 Dynamic Type | CONNECTED | PASS_SCOPED | 실제 iPhone 15 캡처와 설정·기능·연결 이동 | current VISUAL_REVIEW |
| VoiceOver·전 Dynamic Type·iPad | PARTIAL | NOT_RUN | 전체 조작·크기·기기 조합 미실행 | current VISUAL_REVIEW |
