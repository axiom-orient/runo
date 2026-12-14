# 제품 규격 — Runo

이 문서는 Runo public behavior와 수용 기준을 정의한다. 정확한 API와 schema는 연결된 source가 정본이며 first-party format 경계는 [clean-break ADR](adr/003-v1-clean-break.md)를 따른다.

## 승인 대상과 실행 결과

기본 `SkillIntentRouterService`에서 `run_intent`를 승인할 때는 선택한 동작의 인자, 실행기 식별자, 동작 정의를 함께 고정한다. 승인 확정과 실제 호출 시점에 동일성을 확인한다. 다른 이름의 동작 변경은 현재 승인에 영향을 주지 않는다. 해당 실행기를 제거하거나 교체하면 이전 승인으로 새 실행기를 호출할 수 없다. 요청 거절과 결과 조회에는 실행기가 필요 없다.

`SkillIntentHandler`는 생성할 때마다 새로운 `executionID`를 부여한다. 앱을 다시 시작한 뒤에도 같은 승인을 이어가려면 앱이 동일한 구현과 권한 범위를 확인한 뒤 저장해 둔 UUID를 명시한다. 동작·계정·권한 범위가 달라지면 새 UUID를 사용한다. 임의로 주입한 `SkillIntentService`와 `SkillRuntimeClient` 내부의 실행기 선택은 해당 구현이 책임진다.

관리형 세션에 미결 도구 호출이 남아 있으면 저장한 실행 스냅샷의 해시와 세션의 지침·응답·Skill 식별자를 확인한다. 결과 조회와 확정에는 당시 도구 정의만 전달한다. 정상 실행 재개 시에는 현재 도구 계약과 다시 대조한다. 실행 스냅샷을 가리키는 세션에서 필요한 파일을 읽을 수 없으면 현재 도구로 대체하지 않는다. 미결 호출이 없는 대화와 원래 승인 요청만 남은 대화는 실행 파일 없이 열 수 있다.

## 계정별 저장과 전송

앱은 계정별로 대화 저장 위치를 나눈다. 제공자가 `ModelRuntime.conversationScope`에 UUID를 지정하면 Agent는 이 값을 대화에 기록한다. 새 실행기로 같은 대화를 이어 갈 때 저장된 값과 현재 값이 같아야 한다. 어느 한쪽에만 값이 있거나 서로 다르면 모델에 전송하지 않는다. 제공자가 범위를 지정하지 않고 대화에도 값이 없으면 기존대로 실행한다.

분기한 대화는 원래 범위를 유지한다. 대화 기록의 조회나 미확정 도구 결과의 확인에는 모델 전송이 필요하지 않다. 정리된 대화에서 사용자가 명시적으로 제공자를 전환할 때만 새 대상의 범위를 저장한다. UUID는 권한을 부여하지 않으며 모델 요청에 넣지 않는다.

## 발화 출처와 분기

자동 이어쓰기 표시와 분기 출처는 실행 계층이 기록한다. 호출자가 직접 지정하면 대화를 변경하기 전에 거절한다. 분기할 때 도구 결과를 제외한 실제 복사 개수를 기록하며 원본 세션 ID와 분기 명령 기록, 복사 개수는 제공자 요청의 메타데이터에서 제외한다.

관리형 분기는 시스템 지침을 유지한다. 복사된 사용자 메시지를 새 발화로 장기 기억에 저장할 수 없다. 분기와 새 발화 없는 대기 재개에서는 새 응답 옵션을 받을 수 없다. [사용 방법](AGENT_MANAGEMENT.md#캐릭터의-현재-장면)을 따른다.

## 필수 기능·전제조건

Host는 지원 toolchain/OS의 필요한 public product를 의존하고, 명시 provider/model 또는 ModelClient, 유효 storage root, 승인 정책, 필요한 ToolPack/service를 구성한다. provider credentials/model resources/OS permission 및 application lifecycle은 host 책임이다. 무권한·미준비는 성공 대신 명시 오류다.

| 계약 ID | 필수 의미 | 관찰 가능한 수용 기준 | API·schema 원본 |
|---|---|---|---|
| N01 | provider-independent session 실행 | run/send의 입력·model/tool 결과·session revision을 저장하고 다시 읽을 수 있음 | [Agent](../Sources/Runo/Public/Agent.swift), [SessionSnapshot](../Sources/RunoDomain/Values/SessionSnapshot.swift) |
| N02 | 입력·capability·자원 검증 | invalid schema/unsupported modality/tool/output/limit는 해당 effect 시작 전 오류 | [Core contracts](../../../Model/LanguageModelCore/Sources/LanguageModelCore/Contracts/ModelContracts.swift), [ToolCallValidator](../Sources/RunoExecution/Tools/ToolCallValidator.swift) |
| N03 | approval/typed execution | 등록된 executor+정확한 schema+host 승인이 충족돼야 effect를 시작. metadata는 승인 아님 | [ToolSchema](../../../Model/LanguageModelCore/Sources/LanguageModelCore/Schema/ToolSchema.swift), [Agent processor](../Sources/RunoExecution/AgentLoop/AgentLoopToolProcessor.swift) |
| N04 | operation identity·revision | queue/edit/retry/fork와 재개는 유효 state/precondition 아래 수행; 충돌·stale를 덮어쓰지 않음 | [Agent public API](../Sources/Runo/Public/Agent.swift), Domain/Store 원본 |
| N05 | wait/recovery | 승인·signal/time·model/tool 결과 불명·claim release를 조회·조정·재개. host 깨우기 없이 자동 daemon 보장 안 함 | [Agent](../Sources/Runo/Public/Agent.swift) |
| N06 | durable effect와 artifact | 파일 bytes/digest·session 참조·effect 결과가 일치하며 publication 실패가 드러남 | [result handler](../Sources/RunoExecution/AgentLoop/AgentLoopToolResultHandler.swift), [store](../Sources/RunoStore/SQLite/SQLiteSessionStore.swift) |
| N07 | invocation 수명 | reserve와 실행 start를 분리; terminal·stream 종료·cancel/drain·shutdown을 관찰 가능하게 처리 | [ModelRuntime](../../../Model/LanguageModelRuntime/Sources/LanguageModelRuntime/ModelRuntime.swift), [ModelRunControl](../../../Model/LanguageModelRuntime/Sources/LanguageModelRuntime/ModelRunControl.swift) |
| N08 | identity/authority 보존 | ManagedAgent의 Agent ID/provider/model/Soul/Skill pin이 다른 session에 섞이지 않음 | [Manager](../Sources/RunoManager/AgentManager.swift), [AgentDefinition](../Sources/RunoManager/AgentDefinition.swift) |
| N09 | first-party 형식별 단일 현재 버전 | 현재 형식만 읽고 쓰며 구버전·필수 필드 누락을 명시적으로 거부. 자동 변환·초기화·구형 effect 재실행 금지 | 해당 source declaration·[ADR003](adr/003-v1-clean-break.md) |

공개 타입의 정확한 필드·enum·기본값·한도는 연결된 Swift 선언과 schema가 정의한다. 문서의 새 JSON 예시가 별도 authority가 되지 않는다. target별 boundary 상세의 source links를 함께 따른다.

## 입력·출력·오류 의미

관리형 세션의 모든 후속 실행은 원래 실행 스냅샷을 참조한다. 유효 지침·응답 설정과 정책·선택한 Skill·도구 계약을 검증할 수 없으면 실행을 차단한다. 기존 응답 정책을 다시 실행하거나 현재 설정으로 대체하지 않는다. 작업 중 설정 변경은 다음 새 작업에 적용한다.

프로젝트 지침의 병합 키는 `runo-merge:`다. 기본값 `append`는 기존 지침을 유지한다. `replace-parent`는 가장 가까운 상위 지침을, `replace-project-chain`은 상속한 프로젝트 지침 전체를 대체한다. 다른 키나 값으로 상위 지침을 제거할 수 없다.

조회와 결과 대조에는 실행기를 연결하지 않는다. 승인 요청에 포함된 계약이나 원래 스냅샷에서 필요한 도구 정의를 읽는다. 정책이 달라져도 이런 확인은 가능하다. 명시적인 거절과 요청 종료는 제공자 없이 승인 원장과 종료 상태를 함께 저장한다. 거절 후 모델 응답까지 요청한 경우에는 후속 실행 규칙을 따른다.

승인 대기는 원래 `ApprovalRequest`의 대상 호출·도구 정의·요청 ID를 함께 저장한다. 복원은 저장한 원형을 표시하고, 승인 실행 전 현재 등록 정의와 전체 일치를 확인한다. 정의가 달라지거나 원형이 없으면 승인하지 않고 대기를 보존한다. 거절은 도구를 실행하지 않는다. 설정 UI의 재표시나 앱 복귀를 위해 실행을 취소하거나 승인을 새로 생성하지 않는다.

| 경계 | 입력·전제 | 출력·오류·금지 |
|---|---|---|
| model | canonical ModelRequest, 명시 selection, 지원 capability·한도 | ModelEvent/ModelTurn 또는 오류. 계정/모델/billing path 무음 교체 금지 |
| tool | 등록 이름, typed arguments, context/session identity, approval | ToolResult/ArtifactWriteRequest 또는 명시 실패. 실행·publication 결과 불명은 별도 보존 |
| durable data | owner scope, schema version, 필수 필드, ID/revision/path/digest | 정확한 decode 또는 unsupported/corrupt/conflict 오류. 기존 잘못된 파일을 빈 state로 취급 금지 |
| artifact edit input | 실제 inline bytes 또는 해석 가능한 현재 session artifact 참조+exact digest | 존재·유형·scope·bound·integrity가 확인된 bytes만 사용. opaque ID로 이미지를 발명하지 않음 |
| provider/OS callback | 명시 host lifecycle, request identity, permission/availability | 대응하는 현재 operation 결과만 반영. cancel 이후 stale callback으로 최신 state 덮기 금지 |
| recovery | pending effect/claim/session identity + 실제 관찰 또는 승인된 reconciliation | 조정 결과와 후속 continuation 결과 분리. 앞의 commit을 뒤의 오류 때문에 미반영처럼 보고 금지 |
| discovery | 등록된 library/capability/tool metadata | 발견 결과와 실행 권한·실서비스 검증은 구분. concrete service 없는 곳에 stub 성공 금지 |

오류 구분은 invalid/unsupported, denied/unavailable, conflict/stale, definite execution failure, unknown external outcome, persistence/publication/cleanup failure를 보존해야 한다. 모든 오류를 하나의 빈 결과나 성공 status로 바꾸지 않는다.

## 실행 점유와 모델 취소

`AgentApproval.deferToHost`를 선택한 실행은 첫 필수 승인 요청을 저장하고 `.waiting`으로 반환한다. 대기 중 해당 도구와 뒤따르는 도구는 실행되지 않는다.
`resolveApproval`은 정확한 저장 승인 ID에 적용된다. 승인·거절 결정과 대기 해제를 한 트랜잭션에 기록한 뒤 실행을 진행한다. 완료되거나 다른 요청을 가리키는 승인 ID는 거부한다.
이 계약은 모델이 제안한 도구와 `executeTool`로 제출한 도구에 적용한다.

실행과 provider-independent recovery는 같은 `AgentStorage`의 `SessionExecutionAuthority`를 통과한다. claim release 실패와 release retry도 이 owner에 귀속된다. `coordinatorOnly`는 이 공유 storage 범위만 보호하며, 별도 storage/process의 상호 배제에는 `.sharedClaimRequired`를 사용한다.

`ModelRun.cancel()`의 완료는 runtime 소비 pump 종료를 뜻한다. buffered adapter producer, native drain, remote effect의 종료나 rollback을 증명하지 않는다. model run 생성 후 cancellation/deadline은 기존 `waiting/modelInvocation`과 started receipt를 유지한다. caller cancellation은 그대로 반환하지만 자동으로 definite failure/retry 권한으로 바꾸지 않는다. 미해결 invocation은 기존 recovery API로 관찰·조정한 뒤 재개한다. provider 진입 전 취소는 예약을 해제하고 provider를 호출하지 않는다.

## 선택 기능·활성 조건

선택 기능은 default Manager 등록 여부와 무관하게 정당한 public 사용 방식이다. 각 product는 필요한 host 주입점을 공개하고 독립 consumer에서 조립 가능해야 한다. 선택되지 않은 기능을 kernel 필수 dependency로 승격하지 않는다.

| 기능 | 활성 조건·호출 | 보존할 의미·수용 기준 |
|---|---|---|
| Skills/SkillsWeb | 선택된 immutable Skill snapshot; tool-capable runtime; 필요시 명시 script runner | catalog→load_skill→read_skill_file; run_js는 local-pure/기본 disabled; run_intent는 exact selected binding+handler schema+approval |
| Native writing / character | Manager response 설정 또는 직접 Agent의 turn augmentor | 현재 언어 지침만 로딩, soul+프로필 대화, 윤문 시 원문 목소리 보존. Swift 검사는 의미 성공을 주장하지 않음 |
| Memory | host controller/transcript source/decorator/tool pack 조합 | source·scope·provenance 보존, 요청 전 회수와 post-response capture 구분, 삭제/forget 범위를 명시 |
| Goals | host evaluator/runner/store/claim/continuation | bounded 목표 상태와 실행 session state 분리, 근거 없는 satisfied를 강제하지 않음 |
| Evolution/EvolutionSkills | dataset·candidate/evaluator·report store + 명시 승인 adapter | review와 apply 분리; apply 시 원본 digest/precondition 재확인; 보호된 Skill의 정책 유지 |
| Consensus | explicit routing selector 또는 직접 runner/roles | 비용·round 한도, strict role output; 합의는 사실/권한 확정 아님 |
| Browser/HTML | Apple host-owned WebKit session+정책·callbacks | page revision/node identity, navigation/JS/cancel/host transfer 분리. interactive HTML과 pure Skill script 계약 혼동 금지 |
| Files/native Tools | host sandbox/service와 OS permission/entitlement | 각 파일/Calendar/Contacts/Photos/Health/Maps/NFC/Speech/Vision/AppIntent별 실제 결과·오류 유지 |
| Web | concrete WebSearchService/WebFetchService 주입 | provider cursor/redirect/network 정책과 tool input/output validation 분리 |
| MCP | host client/transport/auth/process lifetime | bounded discovery/schema/output, explicit remote error, readOnlyHint만으로 approval 생략 금지, reconnect host-owned |
| native providers | qualified local model/SDK/OS/기기·capability | wrapper/engine/resident lifetime별 cancel/drain/unload를 구분하고 unsupported 요청 사전 거부 |
| ChatGPT image capability | 명시 account+schema+approval+실제 image input(편집) | canonical images.generate/edit, PNG facts와 요청 constraints, artifact publication, no silent provider fallback |

## 이미지 산출물 수용

일반 tool은 `images.generate`와 `images.edit`이며 effect Skill은 recipe/intent binding만 제공한다. 생성 입력의 prompt/background/quality/size/output filename, 편집 입력의 inline/reference 배타 조건은 [ChatGPTImagesCapability](../Packages/ChatGPTImageCapability/Sources/ChatGPTImageCapability/ChatGPTImagesCapability.swift)의 schema를 따른다.

반환 bytes는 파일 형식·bound·width/height·digest를 확인하고 명시 alpha 요구는 실제 decode로 판정한다. `verified`는 해당 deterministic 제약이 확인됨을, `structural_only`는 충분한 판정이 없음을, `needs_repair`는 관찰한 제약 불일치를 의미한다. [검증 원본](../Packages/ChatGPTImageCapability/Sources/ChatGPTImageCapability/ChatGPTImageVerification.swift)을 따른다.

실패 제약의 진단 artifact를 저장하는 것은 허용하되 성공으로 표시하지 않는다. artifact 저장 성공·사용자 요구 충족·예술적/의미적 품질은 서로 다른 판단이다. correlation ID는 remote exactly-once 보증이 아니다.

## first-party 형식·clean break 수용

새 first-party 저장/교환 형식마다 하나의 owner·version 식별자·producer·strict decoder·오류 정책을 정한다. transient 값 타입과 외부 protocol까지 동일 전역 version enum에 묶지 않는다. 이름이 바뀌면 schema/metadata/tool IDs/hash domains/JS entrypoint/Keychain scope/path/release consumers를 함께 갱신한다.

승인된 형식의 정상 round-trip, missing required field, unknown/old/future version, 잘못된 타입·ID·path·digest, 동일 identity의 다른 payload, 재시작 읽기를 시험한다. unsupported persisted data는 오류로 남기고 빈 상태로 복구한 것처럼 보이지 않는다. 없는 파일의 최초 bootstrap은 별도 정상 경로다.

형식별 현재 계약은 [ADR003](adr/003-v1-clean-break.md)을 따른다. Memory projection과 model invocation은 현재 v2 형식만 허용하며 구버전 reader와 migration을 제공하지 않는다. 지원하지 않는 effect 기록은 복구 오류로 남기고 provider에 다시 전송하지 않는다. 기존 데이터는 자동 변환하거나 삭제하지 않는다. 새 저장소를 사용할 때는 별도 data root를 명시하며, 미해결 외부 effect가 없다고 간주해서는 안 된다. 외부 SDK/OS/model revision과 third-party notices는 원래 계약을 유지한다.

## 지식·장기기억 확장 수용 경계

선택된 외부 지식 서비스에 연결할 때 source ID/revision·scope·획득/유효 시점·출처·확정/추정/충돌을 구분한다. 지식 문서는 데이터이고 Soul/approval을 덮어쓸 권한이 아니다.

Agent commit과 외부 knowledge commit은 별도 authority다. 외부 factual owner를 사용하는 managed Agent는 `AgentKnowledgeOwnership.externalKnowledgeBase`를 선택해 local `MEMORY.md` writer를 동시에 활성화하지 않는다. Runo가 외부 knowledge system의 outbox/cursor/API를 소유하거나 integration adapter를 필수화하지 않는다.

사용자 변경·망각은 원본·projection·prompt cache·export 정책에 맞게 전파한다. 외부 반출 파일 회수와 transcript 보존의 한계를 설명한다. recall 성공뿐 아니라 재시작 후 실제 tool arguments가 올바른지 검증한다.

같은 scope의 지식 writer는 하나로 식별되어야 하며 transcript·실제 model input·curated fact·추출 memory를 이름만 달리하여 같은 정본으로 병렬 관리하지 않는다. 본문 저장을 참조로 바꿀 경우 실제 model request와 복구 fingerprint를 정확히 재구성할 수 있어야 한다. 구체 외부 SDK·schema·package 채택은 별도 결정이며 이 규격이 승인하지 않는다.

## 검증 계약

독립 public consumer compile, focused/integration tests, 실제 플랫폼·provider·peer·OS 결과를 구분한다. mocks/scripted clients는 내부 계약의 증거일 뿐 production 기능의 proof가 아니다. build/test/runtime/미적용 상태와 source identity·command·환경·관찰 산출물을 연결한다. release archive integrity와 product qualification은 별도 gate다.

## durable request admission

ModelClient.invocationSemantics는 provider port의 의미 계약이다. default exactRequest는 전달된 request를 숨은 augmentation 없이 소비한다는 계약이며 arbitrary 외부 구현의 정직성을 runtime이 자동 검증한다는 뜻은 아니다. MemoryModelClient는 standaloneOnly이고 ModelRuntime.init은 이를 invalidConfiguration으로 거부한다. 동일 제약을 감싼 first-party routing wrapper는 base 계약을 전파해야 한다. standalone generate/stream/controller API는 보존한다.

취소된 standalone memory preparation의 late 결과는 base provider에 진입할 수 없다. sync가 이미 수행한 memory I/O의 rollback을 보장하는 계약은 아니다. 명시 Consensus aggregate는 별도 child operations를 가질 수 있으며 outer input과 물리적 단일 provider request를 같다고 설명하지 않는다. Core와 optional qualification은 독립이다.

## standalone memory의 reset·forget·늦은 결과

`MemoryController.delete(scope:)`는 기존 projection 초기화다. 원래 transcript가 있으면 다음 sync에서 다시 수집할 수 있다. 추가된 `forget(scope:)`는 같은 workspace/profile/user/namespace의 관찰한 projection을 제거하고, 관찰한 session별 message-count prefix와 원문 message ID를 durable 억제 상태로 남긴다. sessionKey는 provenance이며 별도의 기억 격리 경계가 아니다. 망각 이후 재시작·재동기화·동일 message ID의 직접 capture 또는 fork가 기존 입력을 부활시킬 수 없다. 새 tail은 수집할 수 있고 다른 scope는 보존한다. reset은 이 억제 상태를 지우지 않는다.

reset과 forget은 해당 scope의 durable generation을 같은 transaction에서 증가시킨다. sync는 외부 transcript의 첫 await 전에 generation을 확보하고 plan/page commit 때 재확인한다. consolidation은 event·checkpoint·generation을 함께 읽은 뒤, 모델 응답을 확정할 때 generation과 checkpoint를 다시 검사한다. 늦은 결과는 `stale_sync_result` 또는 `stale_consolidation_result`로 거절하며 checkpoint 값이 우연히 같아진 경우도 허용하지 않는다.

망각 범위는 이미 관찰한 입력이다. 원래 Agent transcript, 관찰하지 못한 과거 입력, 새 ID로 다시 작성한 내용, 외부 export·backup·이미 만든 prompt를 전역 삭제하는 API가 아니다. 억제 metadata에는 원문 본문·quote를 저장하지 않지만 session/message ID 자체는 남는다. 사용자에게 전체 데이터 삭제라고 설명하지 않는다..
