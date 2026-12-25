# Runo — ARCHITECTURE

## 설계 원칙

코어에는 요청과 결과를 표현하고 검증하는 데 필요한 계약만 둔다. 새 연결은 기존 계약으로 추가하고 제거할 수 있어야 한다. 연결 하나를 빼도 다른 연결의 권한, 대화 기록, 실행 상태가 바뀌지 않아야 한다.

## 모델과 앱의 경계

일반 대화와 캐릭터 대화는 실행 경로를 공유한다. 캐릭터 프로필은 표현을 정하고 장기 기억의 소유자는 앱이 별도로 정한다. [선택표](API.md#대화-방식과-장기-기억)대로 앱이 도구를 제공하면 [ManagedKnowledge](../Agent/RunoPackage/Sources/RunoManager/ManagedKnowledge.swift)가 한 범위의 승인된 읽기만 허용한다. Manager는 RunoMemory나 Folio를 가져오지 않는다.

[캐릭터 대화](CHARACTER_AGENTS.md)에서 AgentManager는 생성에 쓸 프로필과 현재 장면을 다룬다. 독립 제품 [RunoPersona](../Agent/RunoPersona/README.md)는 성향·관계·확정된 사건에서 행동과 반응을 계산한다. 두 제품 사이에 의존성이 없다. 호스트가 필요한 제품을 고르고 원장, 표현, 입력 분석, 실제 행동을 연결한다.

앱이 기능별로 필요한 모듈을 고른다. Runo는 iPhone·iPad와 Apple Silicon Mac에서 같은 실행·중단·승인 계약을 사용한다. OS 전용 도구와 권한은 호스트가 선택한다.

| 용도 | 의존 방향 | 경계 |
| --- | --- | --- |
| 간편 호출·이미지 인식 | 앱 → 독립 Lino | 앱이 허용한 결과만 Runo에 전달한다. 같은 대화를 두 곳에 기록하지 않는다. |
| 앱이 인증하는 텍스트 요청 | 앱 → [Google Interactions 또는 Claude Messages](../Providers/RemoteText/README.md) → 모델 계약 | 앱이 허용한 전송 함수에 본문만 전달한다. 두 제공자는 서로 의존하지 않고, 실행 수명과 대화 기록은 기존 Runtime과 Session이 맡는다. |
| 다운로드 모델 | 앱 → MLXProvider → 모델 계약·실행·파일 저장 | Agent·채팅 화면·서버 계정 없이 사용할 수 있다. |
| 선택형 채팅 | 앱 → RunoChatUI → Manager·ModelHub·RunoUI | 앱이 실행할 모델과 직접 소유한 모델의 해제 동작을 전달한다. |
| 기본 채팅 구성 | 앱 → RunoUIIntegration → RunoChatUI + 구체 제공자 | Apple·MLX·LiteRT·LEAP·서버·계정 연결과 모델별 설정을 조립한다. |
| 선택 구절 | Folio → [FolioReadingAgent](../Knowledge/FolioReadingAgent/README.md) → ChatGPTProviderConnector → ModelRuntime | Folio가 원문과 권한을 재검사하고 기존 계정 세션을 공유한다. |
| 개인 지식 도구 | 앱 → [FolioAgentTools](../Knowledge/FolioAgentTools/README.md) → FolioCore·RunoDomain·LanguageModelCore | 앱이 자료함과 읽기 범위를 정한다. Folio가 근거를 확인한다. 외부 지식 모드에서는 로컬 MEMORY.md를 만들지 않는다. |

Runo의 `LinoProvider`는 서버 연결만 담당한다. 독립 Lino의 자동 라우터를 Agent 실행 경로에 넣지 않는다. Folio를 쓰더라도 실행 승인, 미확정 효과와 복구 기록은 Runo가 관리한다. 설치 조합은 [패키지 안내](PACKAGING.md#minimal-model-and-ui-graphs)에서 설명한다.

개인 지식 도구는 허용 범위를 도구 정의에 고정한다. Manager가 모델 목록과 대화 실행에 같은 기기 내 제한을 적용한다. Runtime은 등록된 연결의 실행 위치만 확인한다. 모델 코어, Runtime, Agent와 공통 UI에는 Folio SDK 의존성이 없다. 자료함 접근 권한과 동기화는 앱이 맡는다.

모델 코어는 Foundation과 CoreFoundation만 가져온다. Runtime은 Foundation과 모델 코어만 가져온다. Apple SDK의 버전 분기와 도구 변환은 [Apple 제공자](../Providers/AppleSystemModel/Sources/AppleSystemModelProvider/FoundationModelsClient.swift)에 둔다. 공개 스트림 수집·시간 제한 함수는 기존 Core 호출 계약을 유지한다. 실행 등록과 종료, 모델 해제는 Runtime과 제공자가 담당한다.

[현재 구현](IMPLEMENTATION_STATUS.md) · [버전별 기능](PACKAGING.md#지원-버전과-기능) · [의존성 경계 규칙](../tools/check-boundaries.py)

## Composition·의존 방향

아래는 소스 조립 관계이며, 실제 원격 배포 제품과 로컬 패키지 선택 범위는 [SwiftPM 배포 안내](PACKAGING.md#remote-product)를 따른다.

```text
Host composition
├─ NativeLanguageModels → ModelSession → ModelRuntime → LanguageModelCore
├─ Runo → LanguageModelRuntime / LanguageModelCore
│  └─ 선택 AgentManager / Skills / Memory / Goals / Evolution / Consensus / OS tools
├─ ASK → 자체 knowledge/source/evidence/application packages
│  └─ 선택 ASKTutor / document / capture / UI / MCP / Apple adapter
└─ 선택 integration adapters
   ├─ ChatGPTAgent / ChatGPTImageCapability → Agent + 해당 ChatGPT service
   ├─ ASKAgentTools → Runo tool contract + ASKClient
   └─ RunoMCP → Agent + external MCP

Providers → Core/Runtime + vendor SDK / ModelHub / ModelArtifactStore
FoundationModelsBridge → Core + Apple FoundationModels
Qualification → 필요한 production products (반대 의존 금지)
```

루트는 범용 package collection이다. Root manifest는 기존 Agent/model/provider/account/image/knowledge/UI target을 각각 concrete product로 공개한다. 앱 이름의 product나 조합 target을 두지 않는다. 앱은 필요한 product를 선택하고 구체 모듈을 직접 import하며 host composition을 소유한다. Core/kernel의 의존 방향과 concern별 state owner는 배포 방식과 무관하게 유지한다.

Agent kernel은 concrete provider·ASK·façade를 import하지 않는다. Providers는 Agent 승인/저장소를 import하지 않는다. same-process Swift composition에 새 HTTP/MCP gateway나 global manager를 끼우지 않는다. 이전 Aco 보관 API와 과거 배포 도구는 명시적으로 폐기했다. 현재 provider만 연결하며 하위 라이브러리 호환이나 데이터 이행 경로를 두지 않는다.

## Authoritative owner

| concern·scope | owner | 소유하지 않는 것 |
|---|---|---|
| request/event/schema/descriptor | LanguageModelCore 값 계약 | credentials, run state, DB |
| 한 run admission/terminal/drain | ModelRuntime | 대화 전체, Agent 승인, native unload 정책 |
| 한 대화의 committed history | ModelSession; SessionLedger는 pure transition | 다른 session/history, provider 수명 |
| host config별 runtime 재사용 | ModelExecutorStore | 전역 자동 dedup/병렬 pool/provider 선택 |
| 직접 native backend load/final release | LocalBackend + 해당 provider resident | Agent operation cleanup |
| credential/transport/native mechanism | 구체 provider | Agent/ASK domain authority |
| Agent 승인·effect identity·복구 | Runo domain/execution | knowledge 정본, remote rollback 보장 |
| session/effect durable refs | Agent Store | 외부 서비스 전체 transaction |
| source/knowledge/receipt/journal | ASK의 domain별 owner | Agent execution approval |
| artifact bytes/lease/publication | ModelArtifactStore 또는 해당 artifact adapter | 모델 선택·대화 transcript |
| UI 표시·편집·연결 intent | RunoUI와 RunoChatUI | domain/credential authority를 복제하지 않음 |
| namespace·원문·도구 범위·OS 권한·scene 조립 | host | 공통 SDK가 권한이나 전송 범위를 임의 확장하지 않음 |

## 채팅 화면과 저장소

[컨트롤러](../UI/Chat/Sources/RunoChatUI/AgentUIController.swift)는 대화 선택과 사용자 요청을 연결한다. [모델 목록](../UI/Chat/Sources/RunoChatUI/AgentUIModelCatalog.swift)은 준비 상태와 설치 목록을 조회한다. 다른 제공자의 오류가 정상 결과를 지우지 않는다. 현재 모델은 세션에 고정된 선택을 따른다. 아직 대화가 없으면 Agent 정의에서 읽는다.

[설정 편집](../UI/Chat/Sources/RunoChatUI/AgentUISettings.swift)은 초안과 마지막으로 저장을 확인한 값만 보관한다. 파일 비교와 쓰기는 [작업 공간](../Agent/RunoPackage/Sources/RunoManager/AgentWorkspace.swift)이 같은 잠금 아래에서 수행한다. 설정을 바꿀 때 모델 목록과 계정을 다시 조회하지 않는다.

## 저장한 대화의 전송 범위

계정별로 대화를 구분하는 제공자는 로그인마다 임의의 UUID를 생성하고 실행기에 전달한다. Agent는 이를 로컬 대화 기록과 대조한다. 실행기를 매번 새로 만들어도 다른 로그인으로 대화가 넘어가지 않는다. 모델 요청에 이 값은 포함하지 않는다. [계정별 저장과 전송](../Agent/RunoPackage/docs/SPEC.md#계정별-저장과-전송)에서 전환과 복구 조건을 확인할 수 있다.

## Lino와 배포 graph

LinoProviderConnector는 host가 허용한 route·동의·catalog를 소유한다. 내부 RunoLinoTransport는 stateless HTTPS 요청·응답 변환만 담당하며 Account·대화·자동 provider 전환을 소유하지 않는다. 사용자 provider 선택은 Manager의 기존 정의·세션에 저장하고, 공통 UI는 이를 투영한다. 준비 상태 조회가 선택을 바꾸지 않는다.

Root의 원격 배포 manifest와 leaf manifest는 서로 다른 소비 graph다. [경계 검사](../tools/check-boundaries.py)는 평가한 root target 의존성과 Agent의 transitive provider 의존 부재, leaf package와 실제 import를 함께 검사한다. 정적 graph 통과는 SDK link·실기기 실행 증거가 아니다.

## 실행과 상태

`Input → validate → decision/state → effect → observed result → state/commit → output`을 따른다. Agent model 실행은 reserve→durable effect-start→start 순서다. tool 실행은 schema/approval/ledger→effect-start→execute→observed result→commit 순서다.

ModelSession은 pending generation identity와 committed transcript를 구분한다. 취소/실패는 pending을 rollback하고 성공에만 commit한다. Runtime event terminal과 native settlement는 별도이며 provider completion을 기다려야 한다. 실패한 drain을 idle/cleanup 성공으로 바꾸지 않는다.

ModelExecutorStore는 executor type+configuration으로 runtime을 재사용한다. 다른 credential/resident binding을 model 이름만으로 합치지 않는다. 동일 binding은 한 admission lane을 공유한다. caller의 직접 shutdown 뒤 자동 재생성/재시도는 별도 승인 없는 정책으로 추가하지 않는다.

## 수명·동시성·복구

host는 resident당 하나의 LocalBackend를 만들고 필요한 frontend에 같은 runtime을 borrowed로 준다. intake 중단→자기 run 취소→producer/native drain→소유 resource release 순서다. borrowed session/Agent cleanup은 host resident를 unload하지 않는다. shared load의 한 waiter 취소가 다른 caller의 load를 취소하지 않게 한다.

actor는 실제 공유 mutable state에 사용하고 Ledger/plan/schema는 pure value로 둔다. OS/SDK callback은 해당 adapter의 synchronization 계약을 따른다. cancellation은 협력적 signal이며 join/원격 rollback/commit 취소와 동일하지 않다.

Hub install, image generation, ASK apply처럼 write 경계를 지난 후에는 관찰한 receipt를 보존한다. 후속 취소/저장 실패를 효과 부재로 재분류하지 않는다. outcomeUnknown은 증거 확인·조정 없이 자동 replay하지 않는다.

## Persistence와 권한

Agent SQLite transaction, artifact filesystem publication, ASK journal, 원격 service는 별도 transaction domain이다. revision/CAS, identity/digest, explicit receipt를 연결하며 하나의 global transaction이라고 주장하지 않는다. source/evidence index와 UI projection은 canonical journal을 대체하지 않는다.

ASK process-wide mutation lane은 같은 process에서 겹치는 resource roots의 동시 쓰기를 조정한다. cross-process lock·journal recovery는 각 persistence owner의 계약이다. 모델에게 path/approval writer 권한을 주지 않고 고정된 command/actionID를 adapter로 전달한다.

## 선택 기능·확장 조건

Text와 Image는 Account를 공유할 수 있지만 서로를 필수 의존하지 않는다. Image·MCP·ASK/Agent integration은 host가 명시 등록한다. FoundationModelsBridge는 Apple→공통 모델의 단방향 text projection이다.

새 adapter는 source contract, activation 조건, resource owner, cancellation/completion, partial effect, capability declaration, 실제 qualification 경계를 제시해야 한다. public API 이름 이동은 [API_MAPPING](API.md), 지속적인 결정은 [ADR](adr/0005-runtime-and-effect-boundaries.md)을 따른다.

[AppActions · WebActions · VoiceInput 개발 계획](ACTION_LIBRARIES.md)은 세 독립 Swift 패키지의 설계안과 호스트가 실제 앱 동작을 관찰해 에이전트에 돌려주는 절차를 다룬다.

## ChatGPT의 완료 경계

`ModelClientInvocation → ChatGPTSSEInvocation → ChatGPTTransportInvocation`은 서로의 하위 작업을 소유하고 join하는 handle이다. 별도의 runtime/queue가 아니다. URLSession task-complete와 session-invalidated receipt가 모두 관측되어야 transport completion이 확정된다. credential/catalog 공유는 Account/TextSession의 기존 책임이며 Image와 Text를 연결하는 실행 dependency가 아니다.

custom transport가 completion을 제공하지 않으면 관리형 서비스는 I/O 전 invalidConfiguration으로 거절한다. 기존 stream-only 직접 API는 유지한다. 원격 outcomeUnknown과 로컬 drain 실패는 서로 다른 의미를 보존한다.


## Account/producer 소유권 보강

Account actor는 credential/authorization generation·admission·auth Task만 제어한다. `ChatGPTCredentialStoring` → Apple Keychain, `ChatGPTSignInSession` → native PKCE/listener의 I/O 경계를 사용한다. 테스트 전용 port는 production fallback이 아니다.

Transport invocation의 events/cancel/waitForCompletion을 Account/Text/Image가 공유한다. Text는 준비 단계의 drain 실패까지 producer에 전달한다. Runtime의 control/error와 Image shared gate, Account의 identity별 failure roots가 실제 실패 invocation을 유지한다. primary admission 상태의 owner를 추가로 만들지 않으며 resource retention과 policy state를 구분한다.

상세 변경·native qualification은 [최신 리뷰](production/IMPLEMENTATION_REVIEW.md)를 따른다.

## Loopback callback — 순수 상태와 I/O

```text
Account authorization epoch
  → ChatGPTSignInSession (PKCE / selected redirect / native server handle)
    → ChatGPTLocalhostCallbackServer (one private serial queue)
      → ChatGPTCallbackRequest.parse(bytes) → incomplete | invalid | callback(URL)
      → ChatGPTCallbackState transition → cancel/send/receive effects
      ← NWListener / NWConnection / I/O receipts with operation identity
    ← callback result + local drain result
  → Account state/code/token validation → credential commit OR retained failure
```

`ChatGPTCallbackState`만 resource admission과 completion 사실을 소유한다. OS 호출·시계·identity 생성은 없다. connection별 submitted I/O token은 최대 하나이며 정확한 token의 receipt만 반영한다. adapter의 mutable state와 Network callback은 하나의 serial queue에 머문다. caller별 cancellation flag는 등록 이전 취소 race만 닫으며, UUID는 관계없는 caller의 취소를 막는다.

listener 종료와 accepted connection의 종료는 다르다. stopping 중 거절한 connection도 cancelled와 pending I/O receipt가 모두 올 때까지 보존한다. 선택된 HTTP response는 다른 connection을 drain하는 동안 마칠 수 있다. send completion은 원격 전달이나 OAuth 성공의 증명이 아니다. 처음 결정한 callback 결과와 별도의 sticky drain failure는 서로 다른 사실이다.

| 값 분류 | authoritative owner / 예 | 변경 의미 |
|---|---|---|
| Constant | `ChatGPTProtocolProfile.registeredCallbackPorts`, redirect path | 등록된 wire identity; 조절 가능한 timeout 아님 |
| Policy | `ChatGPTCallbackPolicy`: 16 KiB request, 8개 admission, 5초 shutdown | 내부 안전 결정; 초과/미완료는 명시적 실패 |
| Configuration | 선택된 `port`/`redirectURI`, host credential namespace | 한 인스턴스의 immutable binding |
| Settings | host의 제품/model 선호 | callback mechanism에 새 설정을 넣지 않음 |
| Feature Flag | 추가 없음 | compatibility path/silent fallback 없음 |
| State | ledger phase/entries/I/O UUID, waiter/outcome/drain failure | 관측된 수명 사실; configuration으로 저장하지 않음 |

admission 상한은 처리 요청 수를 제한하지 kernel resource나 이미 enqueue된 accept 전체의 절대 상한을 보장하지 않는다. accepted handle은 모두 receipt가 필요하다. 5초 경과는 미증명 종료 실패이지 release 성공이 아니다. 늦은 receipt가 resource를 정리해도 실패를 지우거나 Account admission을 자동 재개하지 않는다. native 실행은 Apple qualification 대상이다.
