# Host 통합 — AgentManager

이 문서는 소비 앱 개발자의 설정·호출·운영 절차를 설명한다. public contract는 [SPEC](SPEC.md), dependency와 state owner는 [ARCHITECTURE](ARCHITECTURE.md), 실환경 검증 절차는 [QUALIFICATION](QUALIFICATION.md)을 따른다.

아래 예시의 provider 준비와 계정·권한은 host가 제공한다.

## 조립과 시작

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

새 세션에는 Agent ID, provider/model과 검증한 실행 snapshot의 SHA-256을 고정한다. snapshot은 SOUL·USER·MEMORY의 유효 지침, 응답 정책, 선택 Skill metadata와 tree identity, 도구 정의를 보존한다. 설정 변경은 새 작업에 적용하고, 기존 세션은 저장된 원래 설정으로 계속한다. 자동 provider fallback은 없다. 원래 snapshot이 없거나 손상됐으면 현재 설정으로 대체하지 않는다. 이 식별자가 없는 이전 세션은 기존 hash drift 거절 규칙을 유지한다.

관리형 metadata의 예약 키는 provider 획득 전에 거절한다. 메시지 페이지 조회는 기존 session state view에서 Agent 소유권을 확인한 뒤 요청한 페이지를 읽으며, 소유권 확인을 위해 전체 대화를 복원하지 않는다. 도구 catalog는 동일한 고정 Skill 입력을 검증하되 실행용 Skill runtime을 만들지 않고 정본 도구 계약을 사용한다.

캐릭터·응답 설정·정책 revision도 고정한다. 기존 세션의 후속 요청은 원래 응답 정책을 사용한다. 새 작업에는 저장된 `RESPONSE.json`이 필수이며 누락·손상 시 기본 설정으로 대체하거나 파일을 재생성하지 않는다. 도구 정의가 달라지면 실행 전에 거절하며 pending approval의 원래 정의·인수·ID는 읽을 수 있다. handler 구현 변경도 구별해야 하는 앱 도구는 `ToolDefinition.metadata`에 계약 revision을 포함해야 한다. 정의가 같은 Swift closure의 내부 의미 변화까지 SDK가 추정하지 않는다.

선택 Skill은 local materialization과 검증을 거친 immutable tree snapshot에서 읽는다. name/description catalog와 본문·resource 로드는 구분한다. Skill 문서/metadata는 권한을 부여하지 않는다. selected Skill이 있으면 해당 runtime의 canonical tool-call 지원이 필요하다. text-only adapter를 조용히 대신 사용하지 않는다.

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
