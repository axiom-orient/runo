# Host 통합 — AgentManager

이 문서는 소비 앱 개발자의 설정·호출·운영 절차를 설명한다. public contract는 [SPEC](SPEC.md), dependency와 state owner는 [ARCHITECTURE](ARCHITECTURE.md), 실환경 검증 절차는 [QUALIFICATION](QUALIFICATION.md)을 따른다.

아래 예시의 provider 준비와 계정·권한은 host가 제공한다.

## 조립과 시작

[대화 방식과 기억 선택표](../../../docs/API.md#대화-방식과-장기-기억)를 먼저 확인한다. 프로필 이름은 표시용이다. 독립된 인물과 일반 업무에는 서로 다른 Agent ID를 사용하고 대화 저장 루트는 계정별로 나눈다. 같은 ID의 이름과 말투를 고쳐도 기존 대화의 내용이나 `MEMORY.md`는 삭제되지 않는다.

Host는 사용할 connector를 명시적으로 구성하여 `ModelProviderRegistry`에 등록하고, `AgentDataStore`, tool packs/executors, 승인 정책을 `AgentManager`에 제공한다. `createAgent`의 provider ID는 등록되어 있어야 한다. 모델 준비·로그인·OS 권한은 해당 provider/host에서 먼저 처리한다.

다음은 이미 구성한 registry와 유효한 selection을 받는 호출 예시다. 특정 계정·모델을 임의로 선택하지 않는다.

```swift
import Runo
import RunoManager
import LanguageModelRuntime

func makeManager(
  dataStore: AgentDataStore,
  providers: ModelProviderRegistry,
  selection: ModelProviderSelection
) async throws -> AgentManager {
  let manager = AgentManager(dataStore: dataStore, providers: providers)
  _ = try await manager.createAgent(
    id: "primary", name: "Primary", provider: selection,
    soul: "근거와 권한을 확인하고, 불확실한 실행 결과는 그대로 보고한다."
  )
  return manager
}
```

이 예시는 초기 생성용이며 idempotent upsert가 아니다. 기존 Agent는 `definition`/`handle`로 열고, `ManagedAgent.run`으로 새 세션을 시작한다. 기본 approval은 `.denyAll`, managed script runner는 disabled다. 필요한 정책·runner를 host가 명시적으로 주입하기 전에는 실행 권한을 부여하지 않는다. 실제 API는 [AgentManager.swift](../Sources/RunoManager/AgentManager.swift)와 같은 파일의 `ManagedAgent`가 정한다.

## 데이터 root와 쓰기 경계

```text
Runo/
├── runo.sqlite3
├── sessions/
└── agents/<agent-id>/
    ├── agent.json
    ├── SOUL.md
    ├── RESPONSE.json
    ├── USER.md
    ├── MEMORY.md
    ├── skills/
    └── config/skills/state.json
```

이는 기본 배치의 상대 구조다. host가 정한 `AgentDataStore` root를 사용하며 credential은 이 root에 넣지 않는다. 공개 Manager/ManagedAgent API로 Agent 문서를 수정한다. `AgentWorkspace`의 process mutex와 `.agent-mutation.lock`은 협조하는 writer 사이의 managed 문서 변경을 직렬화한다. 이 lock을 Skill root 전체의 lock으로 해석하지 않는다.

Soul은 안정된 identity/행동 원칙, USER는 사용자 지시, MEMORY는 `.localCuratedMemory`에서만 사용하는 작고 명시적으로 관리한 사실·결정이다. `.externalKnowledgeBase`에서는 MEMORY 파일 생성·읽기·쓰기·prompt projection을 허용하지 않으며 facts의 truth는 외부 지식 owner에 둔다. transcript의 정본은 SQLite다. 모델/tool 결과는 자동으로 `MEMORY.md`에 승격되지 않는다. 기본 경로는 advanced `RunoMemory`가 아니다. 크기·경로·ID 한도는 [AgentWorkspace.swift](../Sources/RunoManager/AgentWorkspace.swift)의 원본을 따른다.

`RESPONSE.json`은 캐릭터 프로필·언어 fallback·지침 크기 한도를 저장한다. 새 Agent에서 soul을 생략하면 `AgentSoul.default`를 사용한다. `responseConfiguration` / `setResponseConfiguration`으로 응답 설정을 관리하며, 언어와 윤문 모드는 각 사용자 메시지에 지정한다. iOS 전용 스킬과 Swift 검사 API는 [NATIVE_WRITING](NATIVE_WRITING.md)을 따른다.

## 세션 지속과 변경

새 세션에는 Agent ID, 모델과 제공자, [실행 스냅샷](../Sources/RunoManager/ManagedExecutionSnapshot.swift)의 SHA-256을 고정한다. 스냅샷은 SOUL·USER·MEMORY의 유효 지침, 응답 설정과 정책 해시, 선택한 Skill의 메타데이터와 파일 식별값, 도구 정의를 보존한다. 설정 변경은 새 작업에 적용한다. 대화를 이어 쓰거나 제공자를 전환하려면 원래 스냅샷과 세션에 고정한 값이 모두 일치해야 한다. 식별자가 없거나 기록이 손상되면 실행을 중단한다.

관리형 metadata의 예약 키는 provider 획득 전에 거절한다. 메시지 페이지 조회는 기존 session state view에서 Agent 소유권을 확인한 뒤 요청한 페이지를 읽으며, 소유권 확인을 위해 전체 대화를 복원하지 않는다. 도구 catalog는 동일한 고정 Skill 입력을 검증하되 실행용 Skill runtime을 만들지 않고 정본 도구 계약을 사용한다.

[응답 정책](NATIVE_WRITING.md)은 현재 구현 한 가지만 실행한다. 저장된 설정으로 계산한 정책 해시가 다르면 `snapshotChanged`로 중단한다. 새 작업에는 유효한 `RESPONSE.json`이 필요하다. 누락되거나 손상된 설정을 자동으로 복구하지 않는다.

승인 요청 조회와 명시적 거절에는 현재 도구나 제공자가 필요 없다. 진행 중인 효과는 원래 승인 요청 또는 실행 스냅샷의 도구 계약으로 확인한다. 승인을 실행하려면 현재 도구 정의도 일치해야 한다. 같은 이름과 인수를 쓰는 도구의 구현이 바뀌면 호스트가 `ToolDefinition.metadata`에 계약 버전을 명시한다.

선택한 Skill만 고정된 파일 스냅샷에서 읽는다. 모델은 이름 없이 요청받아도 카탈로그의 설명으로 적합한 Skill을 찾을 수 있다. 카탈로그는 최대 64개, 제목·항목·구분자를 포함해 UTF-8 12 KiB까지다. 한도를 넘으면 항목을 몰래 빼지 않고 오류를 반환한다. 본문과 실행 조건 상세는 `load_skill`로 읽는다. 새 대화는 세션 시작 당시 호스트에서 읽기만 가능한 선택 스킬을 별도 안내로 고정한다. 나중에 호스트가 바뀌어도 과거 안내나 요청을 다시 쓰지 않으며, 실제 동작은 항상 현재 호스트의 실행 조건과 승인에 따른다. 스킬 본문과 읽기 기록은 바꾸지 않는다. 문서나 카탈로그는 승인이나 실행 권한을 주지 않는다. 선택한 Skill이 있으면 도구를 호출할 수 있는 모델이 필요하며, 텍스트 전용 모델로 자동 대체하지 않는다. 이 안내가 모델의 자동 선택 자체를 보장하지는 않는다.

사용자가 새 텍스트 대화의 첫 요청에 스킬을 직접 고를 수 있다. 호스트가 현재 선택된 이름을 받아 같은 Manager에서 다음 두 호출을 사용한다.

```swift
let choice = try await manager.skillForNextRun(agentID: "primary", named: "field-guide")
let run = try await manager.run(agentID: "primary", input: userText, using: choice)
```

이름이 없거나 선택되지 않았거나 확인 뒤 스킬 파일·선택 범위가 달라졌으면 추론을 시작하지 않는다. 호출자는 바뀐 선택을 다시 확인한다. 선택은 전체 스킬 설정, 이후 발화, 모델의 도구 선택 모드를 바꾸지 않는다.

Runo는 첫 발화와 호스트가 요청한 읽기를 함께 저장한다. 고정된 스킬 본문을 읽어 그 결과를 실제 모델 요청에 포함할 수 있을 때만 추론한다. 읽기 결과가 저장되기 전에 멈췄다면 같은 세션 ID로 이어서 처리한다. 저장한 결과가 있으면 동일한 읽기를 다시 시작하지 않는다. 이 읽기는 도구 실행 승인이나 별도의 외부 전송 권한을 부여하지 않는다. 읽기 기록을 복사하지 않는 분기에서, 이 첫 요청을 포함하면 확정된 첫 답변 또는 이후 실제 사용자 발화도 선택한 범위에 있어야 한다.

반복 capture는 현재 입력의 SHA-256과 기존 snapshot의 manifest·파일 해시를 모두 확인한 뒤 저장본을 재사용한다. 같은 입력을 staging에 다시 복사하지 않는다. 입력 변경 시 새 snapshot을 만들며, 기존 snapshot의 변조는 오류로 보고한다.

`skillLibrary(agentID:)`로 받은 서로 다른 handle이 같은 standardized root를 사용하면 process-local `SkillWorkspaceAccessCoordinator`를 공유하므로 read·mutation·recovery·secret access가 직렬화된다. 외부 임의 writer와 동시 multi-process Skill 편집을 보장하지 않는다. 필요한 host는 Skill root의 single-writer 경계를 별도로 조정한다. Skill secret은 state transaction과 별도다. FileSkillSecretStore는 private sibling staging file을 완성한 뒤 atomic replace하며 교체 실패 시 기존 document를 보존한다. Apple 기본 Keychain은 service/skillName 범위이며 Agent root별 격리를 뜻하지 않는다.

## 실행·검토·복구

```text
run/send/resume → pinned assembly → Agent → model/tool effect → durable result
inspection/reconciliation/claim-release recovery → ownership check → durable store
```

승인 화면이 있는 host는 조립할 때 `approval: .deferToHost`를 지정한다. `run`·`send`는 접근 승인이 필요한 도구에 도달하면
요청을 저장하고 `.waiting`을 반환한다. `pendingApproval`에서 이름·인수·승인 ID를 읽어 표시한다. 재시작 뒤에도 같은 ID를 사용한다.
사용자가 결정하면 `resolveApproval`에 ID와 결정을 전달한다. 이 호출이 다음 승인 대기나 완료 상태를 반환한다.

`resolveApproval(..., decision: .denied(...), continueRunning: false)`는 모델 없이 거절과 요청 종료를 한 transaction으로 기록한다. 연결이 끊기거나 등록 도구가 제거돼도 동일한 원래 승인 ID를 검증한다. 승인에는 이 종료 옵션을 사용할 수 없다. 기본 `continueRunning: true`의 기존 후속 응답 동작은 유지한다.


모델 없이 `Agent.executeTool`을 호출해도 같은 schema·approval·effect 경로를 통과한다. 다만 **Manager의 `executeTool`은 pinned provider assembly를 요구한다**. 추론 생략과 provider 불필요는 다르다.

pending approval/model/tool effect, artifact/effect 읽기, reconciliation, execution-claim release 복구는 provider를 조립하지 않는 경로가 있다. `resolveToolEffect(..., continueRunning: true)`는 effect 조정을 먼저 확정하고, 그 뒤 continuation을 위해 provider 조립을 시도한다. continuation 오류가 났다고 앞의 조정까지 미반영된 것으로 처리하지 않는다.

모르는 외부 효과는 확인·조정 전 자동 재실행하지 않는다. time/signal wait의 깨우기와 background task 등록은 host 책임이다. Manager는 호출 뒤 자신이 만든 ModelRuntime을 shutdown하지만 LEAP/MLX의 shared resident까지 해제하는 owner는 아니다. 해당 host runtime의 unload는 [PROVIDERS](PROVIDERS.md)를 따른다.

## 설치된 Skill 문서 편집

`SkillLibrary.packageFiles(skillName:)`로 SKILL.md와 supporting files를 조회하고 `packageDocument(skillName:relativePath:)`로 UTF-8 문서를 연다. `savePackageDocument(_:content:)`는 읽은 패키지 전체 digest와 현재 파일을 대조한다. imported 사용자 패키지만 수정하며 identity 변경·잘못된 frontmatter·숨김 경로·symlink·지원하지 않는 바이너리는 거절한다. 기존 workspace transaction으로 파일·선택 상태를 함께 보존하고 저장 결과를 재조회한다. bundle/plugin/web 문서는 읽기 전용이며 기존 실행은 원래 snapshot을 유지한다.

## 캐릭터의 현재 장면

`SOUL.md`는 지속할 행동 원칙, `AgentCharacterProfile`은 성격·배경·언어별 목소리, `USER.md`는 사용자 선호다. `MEMORY.md`는 로컬 지식 모드에서만 읽는 선별된 사실이다. 새 대화를 만들 때 같은 잠금 안에서 파일과 응답 설정을 읽는다. 진행 중인 대화는 시작 당시 설정을 사용한다.

매번 달라지는 배역, 목표, 관계와 기분은 `AgentCharacterScene`으로 전달한다. 같은 계정에서도 등장인물마다 별도 Agent ID를 사용한다. 캐릭터가 설정된 Agent와 명시적인 대화 ID가 필요하다. 다음은 앱이 공동 행사 완료를 확인한 후의 예시다.

```swift
let scene = try AgentCharacterScene(
  agentID: "guide", sessionID: "visit-3", role: "전시 안내자",
  goal: "새 전시와 다시 볼 전시 중 하나를 제안한다",
  relationship: "전시를 함께 본 손님", mood: "반가움",
  recall: .init(sourceID: "visit-2/7", perspective: .shared, fact: "두 사람이 사진전을 함께 봤다."))
let options = try AgentResponseOptions(language: "ko", scene: scene)
let turn = try await manager.run(agentID: scene.agentID, input: "오늘은 어디로 갈까요?",
                                 sessionID: scene.sessionID, metadata: options.metadata)
```

- 직접 경험은 `.participated`, 양쪽의 참여가 확인되면 `.shared`, 목격은 `.witnessed`, 전해 들은 정보는 `.reported`다. 근거가 없으면 `recall`을 생략한다. 출처의 유효성, 계정, 시점과 삭제 여부는 호스트가 책임진다.
- 이어 쓰기는 `send`에 같은 Agent·대화 ID와 화면에서 읽은 `expectedRevision`을 전달한다. 새로운 장면을 전달하지 않은 다음 발화에는 이전 장면을 반복 주입하지 않는다. 교정 모드에서 장면 사용은 거부한다.
- `resumeSignalWait`와 `resumeTimeWait`에서 새 응답 옵션이나 장면을 전달할 때는 새 발화도 함께 보낸다. 발화가 없거나 공백뿐이면 `invalidRequest`로 거절하며 대기를 유지한다. 새 입력 없이 원래 차례를 계속하려면 옵션도 생략한다.
- `fork`의 `throughMessageIndex`는 원래 대화에서 가져올 앞부분의 메시지 개수다. 관리형 대화는 시스템 지침을 포함해야 하므로 1 이상이다. 분기할 때는 응답 옵션을 지정하지 않는다.
- 원본 장면은 복구를 위해 로컬 대화에 남는다. 제공자에게 넘기는 메시지와 요청 부가 데이터에서 원본을 제거한다. 모델은 현재 차례의 지침에 투영된 설명과 기존 발화 내용을 볼 수 있다. 원격 제공자를 사용하면 해당 내용도 전송되므로 호스트가 전송 권한을 먼저 확인한다. 이 API가 외부 전송 동의나 도구 실행 권한을 만들지는 않는다.
- `RunoMemory`를 선택한 앱은 계정·인물·공간별 검색 범위를 따로 설정한다. 단순히 대화 ID를 바꿔도 같은 범위의 과거 기록은 검색될 수 있다. 외부 원장이 있으면 같은 사실을 로컬 기억에 중복 저장하지 않는다.

## 사용자가 고른 기억

분기한 대화에서 `rememberUserMessage`는 분기 **이후** 사용자가 직접 쓴 발화만 받는다. 이전 발화는 원래 대화에서 선택한다. 복사 구간을 확인할 수 없는 분기에서는 기억 저장을 거절한다. 대화 조회와 기억 저장은 별개다.

일반과 캐릭터에 같은 API를 사용한다. 아래는 도구 호출이 가능한 로컬 모델과 현재 계정의 저장 위치를 앱이 준비한 경우다. `response`로 일반 설정 또는 이미 작성한 캐릭터 설정을 전달한다.

```swift
import Foundation
import Runo
import RunoDomain
import RunoManager
import RunoMemory
import LanguageModelRuntime

func createChat(at accountRoot: URL, userID: String, agentID: String,
                providers: ModelProviderRegistry, selection: ModelProviderSelection,
                response: AgentResponseConfiguration) async throws -> (AgentManager, MemoryToolPack) {
  let binding = try AgentMemoryBinding(agentID: agentID, mode: response.conversationMode,
                                       userID: userID, namespace: "travel")
  let index = MemoryController(configuration: .init(dataDirectory: accountRoot.appendingPathComponent("recall")))
  let reads = try await index.tools(for: binding)
  let manager = AgentManager(dataStore: .directory(accountRoot.appendingPathComponent("chats")),
                             providers: providers, toolPacks: [reads], approval: .deferToHost)
  _ = try await manager.createAgent(id: agentID, name: response.character?.name ?? "Guide",
                                    provider: selection, knowledgeOwnership: .externalKnowledgeBase,
                                    response: response)
  return (manager, reads)
}
```

기존 Agent를 다시 열 때는 같은 계정·ID·모드·공간과 저장 위치로 도구를 조립한다. `createAgent`는 최초 생성 시에만 호출한다. 모델이 기억을 검색하면 앱은 일반 도구 승인 화면에서 검색어와 범위를 보여 주고 승인 결과를 전달한다.

```swift
// 사용자가 완료된 대화에서 직접 고른 발화 한 건
let saved = try await reads.rememberUserMessage(
  from: manager.dataStore.storage, sessionID: run.sessionID,
  expectedRevision: run.snapshot.revision, messageID: selectedUserMessageID)
```

`insertedMessages`와 `filtered`를 확인한다. 중복·제외된 내용을 새로 저장했다고 표시하지 않는다. 민감하거나 숨긴 메시지, 도구 결과, 모델 응답, 자동으로 추가된 이어 쓰기 요청은 선택할 수 없다. 생성만으로 대화를 자동 수집하지 않는다. 저장한 발화는 누가 무엇을 말했다는 근거이며 실제로 함께한 사건의 증명은 아니다.

`try await reads.forget()`은 이 범위의 검색 기억을 지운다. 원 대화와 이미 응답에 인용된 내용은 유지한다. 원본을 지우는 기능은 대화 저장소에서 별도로 처리한다.

기존 `MemoryToolPack(memory:scope:)`는 독립 호출용이다. 관리형 대화에서는 `tools(for:)`로 도구를 만든다. 이 경로는 기존의 기본 검색 범위나 다른 계정의 과거 색인을 자동으로 가져오지 않는다. `MemoryModelClient`는 독립 호출 경로이므로 관리형 실행에 중첩하지 않는다.
