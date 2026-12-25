# Runo — SPEC

이 문서는 확정 계약과 수용 기준이다. 실제 충족 여부는 [Current](IMPLEMENTATION_STATUS.md), 세부 public 이름은 [API_MAPPING](API.md), Swift 원본 선언이 소유한다.

## 스킬 파일 읽기

선택한 스킬의 보조 파일만 읽는다. 관리형 세션은 실행 시작 시 고정한 파일을 사용한다. 요청 범위는 Swift 문자 단위이며 파일 크기는 UTF-8 바이트 단위다. 빈 범위는 파일 끝에서만 허용한다.

도구 결과는 원문 조각과 다음 위치, 전체 문자 수, 전체 바이트 수, 전체 파일의 SHA-256을 포함한다. 제공자는 도구 출력을 사용자 지침과 분리한다. [공통 메시지 변환](../Model/LanguageModelCore/Sources/LanguageModelCore/Values/AgentMessage.swift)은 구조화된 출력과 오류 상태를 보존한다.

[읽기 기록 대조](../Agent/RunoPackage/Sources/RunoSkills/Runtime/SkillRuntime+LoadSkill.swift)는 파일을 다시 열지 않는다. 호출 ID, 경로, 범위, 본문, 다음 위치, 전체 크기와 해시 표기를 대조한다. 한 번에 파일 전체를 읽은 경우에는 본문에서 해시를 다시 계산한다. 일부 조각만으로 전체 원문을 검증할 수 없다.

## 필수 계약

| 계약 | 입력·전제 | 출력·오류·관찰 가능한 동작 | 수용 기준 |
|---|---|---|---|
| 공통 model 계약 | 유효 descriptor/request/schema/limits | 같은 request 의미의 events/turn 또는 typed failure | invalid input이 효과 전에 거부되고 변환에서 trap/의미 변형이 없음 |
| 실행 admission | 명시된 runtime과 reservation | 한 lane에서 허용된 run; busy/conflict 명시 | request가 reservation 후 다른 의미로 바뀌지 않음 |
| terminal/drain | provider completion port와 cancellation | producer가 종료한 뒤 terminal/cleanup 또는 drain failure | EOF·cancel 요청만으로 native 종료를 선언하지 않음 |
| 대화 | imported transcript + user input + options | 성공 commit; 실패 rollback; stale generation 무효 | 실패 입력이나 늦은 결과가 committed transcript를 오염시키지 않음 |
| 수명·재사용 | host-owned store/backend; 명시 ownership | 동일 binding 재사용; owned cleanup; borrowed 보존 | 종료 실패를 숨기지 않고 해제 owner 하나 유지 |
| provider 획득 | provider/model selection, availability | identity가 일치하는 access 또는 typed error | 취소된 caller가 새 effect를 시작하지 않고 늦은 owned access를 정리 |
| Hub 설치 | 안전한 주소, explicit compatible backend | 유효한 같은 provider descriptor; 모호성은 choice/error | 취소 후 새 설치 차단, 이미 관찰한 설치 결과를 취소로 지우지 않음 |

`installAndLoad`는 install과 load의 원자적 transaction이 아니다. load 실패가 설치 취소나 파일 부재를 뜻하지 않는다. 단계별 결과가 필요한 caller는 기존 install/acquire API를 명시적으로 나누고 descriptor를 보존한다. 위 설치 결과 보존 기준은 직접 `install`의 관찰된 결과에 적용된다.

`ModelRequest/ModelEvent/ModelTurn/AgentMessage`, `LanguageModel/LanguageModelExecutor`, `ModelClient/ModelClientWithOwnedInvocation`의 실제 정의는 [Core](../Model/LanguageModelCore/Sources/LanguageModelCore/Contracts/LanguageModel.swift)와 같은 directory의 계약 파일을 따른다. 별도 JSON schema 사본을 만들지 않는다.

## 독립 제품의 선택 계약

일반·캐릭터 모드는 저장된 응답 프로필에서 판정한다. 시작한 대화의 모드는 바뀌지 않는다. 장기 기억을 끈 대화도 기존 승인·복구와 대화 기록을 유지한다. 관리형 개인 기억 검색에는 한 사용자·공간·Agent·모드와 구체 저장소에 묶인 읽기 도구가 필요하다. 범위가 다르거나 서로 다른 출처를 섞은 구성은 실행 전에 거부한다. 모델은 장기 기억의 저장이나 삭제를 요청할 수 없다. [대화 방식과 기억 정책](API.md#대화-방식과-장기-기억)을 따른다.

선택형 [RunoPersona](../Agent/RunoPersona/README.md)는 호스트가 허용한 주제와 같은 세계의 공동 참여 기록으로만 행동을 고른다. 관계 역할은 반응에만 영향을 준다. 공동 이력은 유효한 순번마다 한 번만 집계한다. 같은 순번이 충돌하면 이력·회상·제안을 모두 보류한다. 회상 범위를 같은 주제로 좁혀도 공동 이력과 행동은 유지한다. 반응을 다시 계산해도 기억, 도구 승인, 행동의 실행 상태가 바뀌지 않는다. 일반 Agent는 이 모듈을 요구하지 않는다.

[캐릭터 대화](CHARACTER_AGENTS.md)는 호스트가 확정한 인물별 지식과 현재 장면에 한정한다. 장면의 Agent·대화 ID가 맞지 않으면 실행을 거부한다. 이전 차례의 장면과 출처 ID는 모델 요청 부가 데이터로 전달하지 않는다. 행동 제안은 실행 승인이나 완료 증거가 아니다.

기본 [Folio 질문](../Knowledge/FolioReadingAgent/README.md)은 직접 선택한 구절만 사용한다. 구독 모델과 기기 모델을 자동 전환하지 않는다.

[FolioAgentTools](../Knowledge/FolioAgentTools/README.md)는 앱이 연 자료함 또는 지정 문서의 조회만 제공한다. 관리형 Agent는 개인 지식 도구를 외부 지식 모드와 도구 호출이 가능한 기기 내 모델에서만 실행한다. 읽기마다 승인이 필요하다. 도구를 제거하거나 범위를 바꾸면 기존 실행 계약으로 다른 자료를 읽을 수 없다. 기존 대화 조회와 미확정 효과의 확인은 유지한다.

Runo를 선택하면 [Agent SPEC](../Agent/RunoPackage/docs/SPEC.md)의 approval/effect identity/revision/persistence/recovery 의미를 지킨다. 모델의 tool suggestion은 실행 승인이 아니다. ASK를 선택하면 [ASK SPEC](../Knowledge/ASK/docs/SPEC.md)의 source/evidence/plan/receipt/journal 의미를 지킨다.

ASKAgentTools의 mutation은 host-bound plan/actionID, dryRun, Agent의 requireApproval, 실제 apply 순서를 사용한다. 모델이 path/plan을 바꾸지 못한다. 직접 executor를 호출하는 host는 승인 책임을 직접 가진다. apply 후 결과 불명확성은 outcomeUnknown이며 자동 replay를 허용하지 않는다.

ChatGPT image는 text provider의 자동 기능이 아니라 별도 image client/capability/skills 등록이다. 외부 요청 성공과 artifact publication, Agent DB reference commit은 구분한다. MCP/OS 도구는 caller 정책·권한과 외부 effect 불확실성을 보존한다.

### 앱이 직접 인증하는 텍스트 모델

[Google Interactions와 Claude Messages](../Providers/RemoteText/README.md)는 각각 독립적인 선택 제품이다. 사용하려는 모델과 이 모델에 권한이 있는 전송 함수를 한 번에 지정한다. 같은 이름의 모델이라도 전송 함수를 따로 등록하면 기존 실행기를 공유하지 않는다. 기기 내 전용 자료와 도구 실행 권한을 제공하지 않는다.

일반 텍스트만 허용한다. 맨 앞의 선택적 시스템 지침, 이전 질문과 답변의 순서, 마지막 사용자 질문을 유지한다. 지원하지 않는 입력은 전송 전에 거절한다. 요청당 전송 함수 호출은 최대 한 번이다. 답변을 확정하기 전에 취소, 모델 일치, 응답 크기, 완료 상태, 내용 형식을 확인한다. 인증과 통신의 실제 종료는 호스트가 보장해야 한다. 전송 함수가 종료를 확인하지 못한 경우 `ModelExecutorDrainFailure`를 유지한다.

## SDK·배포·비목표

NativeLanguageModels는 공통 Runtime의 편의 façade이며 Apple generic API의 drop-in replacement가 아니다. FoundationModelsBridge의 text-only 계약에 structured/macros/audio parity를 포함하지 않는다. Apple SDK availability와 compile-time symbol 존재는 각각 확인한다.

각 하위 package의 Swift tools/platform/dependency pin은 해당 Package.swift/lockfile이 정본이다. Remote Git URL은 repository-root의 범용 concrete products를 제공하고, 하위 manifest는 source-level 개발·검증 경계로 유지한다. 소비 앱의 product 조합을 SDK에 추가하지 않는다. 하위 package 폴더를 임의로 떼어 배포하지 않는다. [PACKAGING](PACKAGING.md)을 따른다.

전역 model router·자동 cloud fallback·새 retry queue는 이 계약에 포함하지 않는다. 2026-10-07 명시적으로 요청된 native SDK 업그레이드와 보관된 legacy API 폐기는 현재 baseline에 반영한다. 하위 버전 호환이나 데이터 이행을 제공하지 않는다.

## 관리형 네이티브 UI

`RunoChatUI`는 구체 제공자를 직접 참조하지 않는다. `RunoUIIntegration`은 기본 제공자를 조립하고 채팅 UI를 다시 공개한다. iOS 17 이상에서 다운로드형 모델을 등록할 수 있다. Apple 모델 등록은 OS 26 이상으로 제한한다. 저장된 선택의 미지원과 최초 선택을 구분한다. [지원 버전과 기능](PACKAGING.md#지원-버전과-기능)을 따른다.

설정 변경은 파일별로 원래 값과 비교한다. 변경된 파일을 덮어쓰지 않고 초안을 유지한다. 앱이 저장을 확인한 필드만 기준값을 갱신한다. 새 모델을 등록하거나 Skill을 편집해도 진행 중인 대화의 설정은 그대로 유지한다.

MLX의 이미 설치된 모델을 실행할 때 파일이 없어도 재설치하지 않는다. 다시 받는 동작은 사용자가 실행한다. 제공자 전환과 모델 실행 전에는 대상 외에 호스트가 지정한 모델의 메모리를 해제한다. 해제 실패 시 새 실행을 막고 오류를 보존한다. 앱이 빌린 모델의 해제 권한을 컨트롤러에 주지 않는다. 지식 소유자를 지정한 경우 기존 Agent의 설정을 덮어쓰지 않는다.
 기존
`RunoUI`의 presentation-only 의존성과 저수준 API는 유지한다. 통합 UI는
범용 채팅·대화 기록·온보딩·Soul·Skills·계정 연결을 제공하고, Agent 설정·저장은 AgentManager,
인증·Keychain·callback은 ChatGPTAccountSession, 실행 종료는 기존 runtime이 소유한다.
소비 앱은 데이터 root와 계정 actor/namespace, 추가 provider와 앱 도구를 명시한다.
기본 화면은 AI 채팅이며 문서 제목·샘플 데이터·문서 편집을 강제하지 않는다. 앱의 context는
선택적 첨부다. 사용자·AI 메시지는 실제 committed transcript에서 표시하고 후속 질문은 같은
세션을 사용한다. 대화 기록은 채팅에서 접근한다. 외부 앱마다 UI 사본을 만들지 않는다.

등록된 로컬 기본 경로가 준비됐으면 Agent를 생성·재조회하고 바로 작업한다. 미준비 시 같은
작업면에서 준비하며, 외부 전송은 사용자 동의와 실제 인증을 확인한다. 이후 진입은 실제
Agent 정의와 준비 상태를 읽는다. 최초 Agent 생성에서만 준비된 기본 경로를 선택한다.
저장된 선택이나 대화의 provider가 미준비·연결 해제·실패 상태여도 다른 AI로 자동 전환하지 않는다.
다른 provider 사용은 사용자의 명시적 선택을 요구하며 기존 대화·초안·동의와 미확정 효과를 보존한다. 설정 방문·연결 패널을 닫아도 입력을 보존한다.
채팅 메뉴에서 Soul·Skills·계정/모델로 직접 이동한다. 공통 설정·기록 View는 내부 탐색을 제공하며 소비 앱에 별도 router를 요구하지 않는다. 모델이 준비됐으면 선택을 강제하지 않는다. 문서 저장이 거절되면 현재 채팅 설정을 바꾸지 않고 편집 초안을 보존한다. 대화 선택은 실제 세션 조회 성공에만 완료하며 실패 시 기존 세션을 유지한다. Soul은 SOUL.md의 정체성·행동 원칙만 편집하고 USER.md·MEMORY.md·response는 별도 목적 화면으로 제공한다. Skills의 패키지 관리와 선택한 파일 편집을 구분한다. 가져온 사용자 패키지의 문서 저장은 전체 패키지 변경 충돌을 거절하고 기존 SkillLibrary transaction·검증·권한을 따른다. 설치·사용 허용과 대화에서 실제 불러온 상태를 구분하며 본문을 상시 주입하지 않는다.
Soul·Skill 변경은 다음 새 대화에 적용하며 진행 중인 세션을 수정하지 않는다.
Apple 모델은 로컬 모델 중 하나이며 기본 LEAP/GGUF QAD·MLX·LiteRT LFM3 다운로드 경로를 같은 화면에 제공한다. 다른 다운로드형 provider는 소비 앱이 기존 registry·installer에 명시해 연결한다. 다운로드는 사용자 조작, 실제 HubModelInstaller와 artifact 검증을 거친다. 설치 목록·요청 snapshot·계정·실행 owner를 별도로 복제하지 않는다. 모델 변경 시 이전 대화를 보존하고 새 모델의 대화로 입력을 보낸다. 한국어·영어 UI는 View locale을 따르며 글자 확대는 xxLarge를 상한으로 한다.
취소 후에는 기존 실행이 돌아올 때까지 새 생성을 막고 입력을 보존한다.
가져온 Skill은 비선택 상태로 저장하고 지침·출처를 확인한 뒤 사용자가 활성화한다.

계정 연결 UI는 기존 실험적 구독 provider의 begin/complete/cancel/signOut을 호출한다.
브라우저를 열거나 callback을 받았다는 이유로 연결 성공을 표시하지 않는다. 인증 완료에 따른
programmatic dismiss를 사용자 취소로 해석하지 않는다. 실제 Account
status를 다시 읽어 표시하고, 실패·취소·종료 불명을 보존한다. 로컬 기본 모델에서 계정
연결을 요구하거나 자동으로 원격 모델로 전환하지 않는다. 실제 서비스 지원·실계정 로그인은
네이티브 UI와 별도 검증 조건이다.

## 검증 수용 규칙

Requirement → implementation → reachable wiring → observable result → verification을 연결한다. PASS는 명령이 실제 조사한 범위에만 적용한다. fixture success는 native/service qualification이 아니며 environment-excluded branch는 NOT_RUN이다. 실패 명령의 exit/log는 유지한다. 현재 결과를 이 규범에 넣지 않는다.

## ChatGPT owned invocation

- 선택한 모델 ID와 요청에 명시한 모델 ID가 다르면 추론하지 않는다. 한 스트림의 응답 ID와 모델 ID가 서로 모순되면 실패한다. 거절·불완전 응답을 도구 제안으로 변환하지 않는다. 스트림이 끝나고 전송 종료를 확인한 뒤에도 처음 계정이 유효해야 `completed`를 알린다.
- Text `invocation`은 validation 이후 `onStarted`를 최대 한 번 호출하며, task 완료를 기다리는 cancellation-insensitive join을 반환한다. 정상/실패/취소의 하위 SSE/HTTP 정리가 join보다 먼저 끝나야 한다.
- Transport는 task 완료와 session 무효화 receipt를 둘 다 수집한다. 각각만으로 자원 해제나 drain 성공을 결정하지 않는다. callback 중복·도착 순서 반전은 완료를 되돌리거나 앞당기지 않는다.
- 일반 요청 실패는 events의 결과다. 완료 불명은 wait port의 실패다. Text는 기존 ModelExecutorDrainFailure로 Runtime에 전달한다.
- 401 refresh는 이전 HTTP/SSE의 join 이후 기존 횟수 정책으로만 허용한다. sign-out lease guard, mutation uncertainty, approval/receipt 의미를 변경하지 않는다.
- stream-only custom transport에 임의 no-op completion을 만들어 주지 않는다. 관리형 서비스 사용자는 invocation을 구현한다.
- HTTP 완료를 기다리던 소비 Task가 취소되면 완료 후 성공값을 반환하지 않는다. 이 취소가 원격 효과 부재를 증명하지는 않는다.


## Production completion·credential 보강

`signOut()`은 auth admission과 epoch를 먼저 닫고 sign-in/refresh producer를 join한 뒤 credential을 삭제한다. 동시 caller는 동일 cleanup을 join하며 caller 취소가 cleanup을 취소하지 않는다. 모든 서비스의 global shutdown이나 원격 revoke/rollback을 의미하지 않는다.

읽기 실패와 native 종료 실패는 별개다. 종료 증명이 실패한 invocation은 resource owner를 보존하고 재사용하지 않는다. Core retaining failure, Runtime control, Account failure roots, Image shared quarantine는 이 수명을 연결한다. 같은 실패 관측으로 owner 기록을 중복 생성하지 않는다. 자동 reset/recreate/fallback은 하지 않는다.

세부 동작·호환성·미검증 native 영역은 [구현 리뷰](production/IMPLEMENTATION_REVIEW.md)와 [qualification](production/QUALIFICATION.md)을 따른다.

## Loopback callback 계약

한 번만 실행한다: `created → starting → running → stoppingListener → drainingConnections → stopped`. 시작하지 않은 인스턴스는 제출한 native 작업이 없고, connection이 없는 listener는 취소 receipt 뒤 바로 stopped가 될 수 있다. 같은 인스턴스 재시작은 금지한다. acquired candidate를 drain한 뒤 typed EADDRINUSE인 경우만 다음 등록 port를 시도한다.

stopped는 listener cancellation 및 모든 accepted connection의 cancelled와 제출한 I/O의 정확한 completion을 요구한다. EOF, cancel 호출, deadline 경과, callback URL만으로는 부족하다. receipt 누락은 sticky shutdownTimedOut이며 SignInSession/Account ownership chain이 실패한 native handle을 보존한다. 취소된 callback caller도 cleanup을 join하고 cached success를 반환하지 않는다. 경쟁 caller는 기존 owner를 consume/cancel하지 않는다.

parser는 기존 profile의 단일 HTTP/1.1 GET endpoint를 처리한다. String 절단 전에 delimiter/한도를 byte로 확인한다. 완성된 invalid 입력은 즉시 거절한다. Host는 유일하고 선택한 endpoint와 일치해야 한다. body framing, folded/control header, trailing request는 거절하며 Content-Length: 0은 허용한다. OAuth state/code/token 검증은 Account 책임이다. 이는 특정 callback parser이며 범용 HTTP 서버/전체 HTTP 적합성 주장이 아니다.

HTTP 200은 callback 수신 알림이다. browser 알림 실패는 이미 수신한 callback을 되돌리지 않으며 로그인 성공에는 Account 검증과 token commit이 필요하다. receive/send callback의 local drain은 이 semantic 결과와 독립적으로 확인한다.

인증 재시도 인덱스는 0-based다. 음수/범위 밖 입력을 overflow 없이 거부하고 기존 유효 시도 횟수를 유지한다. portable state/parser 회귀와 실제 Apple socket 검증은 별개의 수용 계층이다.
