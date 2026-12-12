# Runo UI — ANALYSIS

## 현재 경계 · 2026-12-12

`RunoPresentation`은 Sendable 표시 값, `RunoUI`는 기존 SwiftUI renderer와 style을 제공한다. 두 product는 domain/provider를 호출하지 않는다. `UI/Chat`의 `RunoChatUI`는 Manager와 등록된 모델 계약을 사용한다. `UI/Integration`의 `RunoUIIntegration`은 구체 제공자와 계정, 모델별 표시 규칙을 연결한다. 앱 전용 façade나 두 번째 Agent/계정/설정 저장소를 추가하지 않는다.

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

기본 채팅은 context 없이 사용한다. 자료를 첨부할 때만 ID/revision/title을 durable session metadata와 모델 입력에 넣으며, 화면에는 입력한 메시지를 표시한다. 설정 복귀와 앱 재실행은 원래 대화·승인·결과를 복원한다. 첨부가 바뀌면 이전 작업의 승인을 막고 완료된 결과의 다음 요청은 새 세션으로 시작한다. 미확정 model/tool 결과는 확인 전 재실행하지 않는다. 화면 이동은 모델 소유권을 바꾸지 않는다. 백그라운드 진입·메모리 경고·심각한 발열에는 등록된 기기 내 모델 실행을 중단하고 종료를 기다린 뒤 메모리를 해제한다. 호스트가 빌려준 모델과 원격 계정은 해제하지 않는다.

## 대화와 설정을 읽는 경로

| Surface·활성 조건 | Caller→Handler | Input·검증 | State/Effect owner | Output·Failure | 근거 |
|---|---|---|---|---|---|
| 새 대화와 이어 쓰기 | RunoView → AgentUIController → AgentManager | 모델 선택·대화 ID·기록 판 | AgentManager와 Agent | 선택이 바뀌거나 뒤늦게 도착한 화면 결과는 적용하지 않는다. | [전송 경로](Chat/Sources/RunoChatUI/AgentUIController.swift) |
| 인물과 기억 편집 | 설정 초안 → updateProfile | 원래 값과 수정한 값 비교 | AgentWorkspace | 충돌하면 초안을 남긴다. 기존 대화의 인물은 바뀌지 않는다. | [초안](Chat/Sources/RunoChatUI/AgentUISettings.swift) |
| 개인 지식이 필요한 대화 | 모델 목록 → providerAvailability | 기기 내 모델과 도구 지원 여부 | AgentManager와 제공자 | 원격 모델은 목록에서 제외한다. | [모델 목록](Chat/Sources/RunoChatUI/AgentUIModelCatalog.swift) |

## 실행 범위

| 기능 | 연결 상태 | 계약 충족 상태 | 검증·적용 범위 | 근거 |
|---|---|---|---|---|
| 캐릭터 설정 | 공통 UI에서 응답 설정으로 저장 | 새 대화에 반영 | Manager의 설정·프롬프트 검사. 공통 UI 조작은 별도 확인 대상이다. | [설정 API](../docs/API.md#설정-저장) |
| 장면별 응답 | 호스트가 Manager에 직접 전달 | Agent ID와 대화 ID 대조 | 앱이 장면을 지정한다. 공통 UI는 임의로 회상이나 외부 작업을 만들지 않는다. | [캐릭터 대화](../docs/CHARACTER_AGENTS.md) |
| 모델 없이 고르는 제안 | 소비 앱이 RunoPersona를 선택 | 제안과 사용자 선택 분리 | 앱별 화면과 게임 상태의 책임은 소비 앱에 있다. | [행동 결정](../Agent/RunoPersona/README.md) |

[소비 앱 예시](../Qualification/RunoConsumer/README.md)와 [출시 판단](../docs/production/QUALIFICATION.md)을 구분한다. 기존 화면과 실행 기록은 최신 소스의 실기기 성공을 증명하지 않는다.
