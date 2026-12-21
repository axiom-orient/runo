# Public API contracts

## 대화 방식과 장기 기억

앱이 두 가지를 독립적으로 선택한다. 모든 조합에서 같은 Agent가 실행·승인·취소·복구를 담당한다.

| 대화 방식 | 설정 | 동작 |
| --- | --- | --- |
| 일반 | `AgentResponseConfiguration.standard` | 사용자 요청과 Soul을 따른다. 캐릭터 장면이 들어오면 저장·모델 준비 전에 거부한다. |
| 캐릭터 | `try AgentResponseConfiguration(character: profile)` | 말투와 배경을 반영한다. 필요할 때만 매 차례의 목표와 경험을 `AgentCharacterScene`으로 전달한다. |

`response.conversationMode`는 프로필 유무에서 계산한다. 별도 토글을 저장하지 않는다. `try await manager.conversationMode(agentID: id, sessionID: session)`으로 대화 시작 당시의 방식을 조회한다. 대화 ID를 생략하면 다음 새 대화에 사용할 설정을 읽는다. 교정·비교·치환은 두 대화 방식에서 공통으로 쓰는 편집 작업이며 캐릭터를 연기하지 않는다.

| 장기 기억 선택 | `knowledgeOwnership` | 읽고 쓰는 경계 |
| --- | --- | --- |
| 끄기 | `.conversationOnly` | 대화 기록과 Soul·사용자 설정을 유지한다. 장기 기억 파일을 만들지 않는다. |
| 짧은 고정 메모 | `.localCuratedMemory` (기본) | 해당 Agent의 `MEMORY.md`를 새 대화에 반영한다. 앱 또는 사용자가 직접 편집한다. |
| 과거 발화 검색 | `.externalKnowledgeBase` + `RunoMemory` | 호스트가 명시적으로 선택한 완료 대화의 사용자 발화만 관리형 경로로 저장한다. 조회에는 승인이 필요하다. |
| 개인 문서와 지식 검색 | `.externalKnowledgeBase` + `FolioAgentTools` | 앱이 지정한 범위의 원문과 지식을 승인 후 읽는다. 쓰기와 동기화는 앱이 소유한다. |

외부 지식은 Agent의 메모 파일 밖에서 관리하는 자료를 뜻한다. 기기 안의 SQLite도 여기에 해당한다. 두 검색 패키지를 같은 Manager에 동시에 등록할 수 없다. `.externalKnowledgeBase`만 설정하면 로컬 메모 파일을 끄고, 별도 검색 도구는 등록하지 않는다.

[로컬 기억 연결 예시](../Agent/RunoPackage/docs/AGENT_MANAGEMENT.md#사용자가-고른-기억) · [Folio 연결 예시](../Knowledge/FolioAgentTools/README.md#문서-한-개-허용하기)

## 인물과 장면

[RunoPersona](../Agent/RunoPersona/README.md)의 `Persona.turn`에 이번 관계와 호스트가 허용한 행동, 실제 참가 기록을 전달한다. `move`는 행동, `history`는 허용된 공동 이력의 횟수·주제 집합·첫 시각과 최근 시각, `memory`는 언급할 사건 한 건이다. 새 주제에 다른 경험을 곁들이지 않으려면 `recall: .sameTopic`을 지정한다. 같은 결과의 `reaction(to:)`로 첫마디와 설명, 기다릴 때의 반응을 구한다. 생성형 대화가 필요하면 호스트가 [AgentCharacterScene](../Agent/RunoPackage/docs/AGENT_MANAGEMENT.md#캐릭터의-현재-장면)에 이번 목표와 회상 근거를 담는다. 두 기능을 독립적으로 사용할 수 있다.

## 스킬 실행과 도구 연결

루트 SwiftPM의 `RunoSkills`는 스킬 계약, `RunoSkillsWeb`은 로컬 WebKit 실행기다. 파일·OS 작업은 `RunoTools`, 브라우저와 HTML은 `RunoBrowser`와 `RunoHTML`, 웹 도구는 `RunoWeb`을 선택한다. 제품을 추가해도 실행 권한이 생기지 않는다.

`read_skill_file`에는 `skill_name`과 `load_skill`이 반환한 `path`를 전달한다. `character_offset`의 기본값은 0이다. `max_characters`의 기본값은 16,384이며 1부터 32,768까지 허용한다. 다음 요청에는 같은 파일과 `output.nextCharacterOffset`을 사용한다. 이 값이 null이면 종료한다. 전체 파일의 `contentSHA256`이 달라지면 두 결과를 이어 붙이지 않는다. [읽기 계약](SPEC.md#스킬-파일-읽기)

`run_js`는 비어 있지 않은 `skill_name`과 `script_name`을 요구한다. 기본 진입점을 쓰려면 `index.html`을 명시한다. `data` 생략과 빈 문자열은 `{}`로 처리한다. 잘못된 JSON은 실행 전에 거부한다. `ToolExecutionDurationEvent.succeeded`는 도구가 오류를 반환하거나 예외를 던지면 false다. 외부 변경의 확정 여부는 효과 기록에서 확인한다.

로컬 실행기는 선택한 스킬의 실행 가능 여부, 대상 플랫폼, 비밀값과 요청 권한을 검사한다. HTML 문서(.html, .htm)는 허용된 경로에서 연다. 독립 .js는 최대 8 MiB의 UTF-8 소스를 읽고 빈 문서에서 정책 설치를 확인한 뒤 실행한다. 두 형식 모두 `window.runoRun(inputJSON, "")`을 정의하고 `SkillScriptResponse`로 해석할 수 있는 JSON 문자열이나 객체를 반환해야 한다. 참조 전용 스크립트는 실행할 수 없다.

앱은 `AgentUIController`의 저장소 기반 생성자 또는 `onDevice`에 필요한 실행기만 전달한다. `skillScriptRunner`에 `DefaultSkillScriptRunner.make()`를 전달하면 지원하는 로컬 스크립트만 노출한다. `skillIntentRouter`에는 승인 대상과 실행 범위가 고정된 `SkillIntentRouterService`를 전달한다. 직접 조립하는 `AgentManager`에서는 같은 라우터를 `skillIntentService`로 전달한다. 기본 설정은 실행기를 등록하지 않는다. 스킬 문서 열람과 동작 실행은 별개다.

Agent가 호출한 실행기는 `ToolExecutionContext.sessionID`와 `callID`를 함께 받는다. 호스트가 직접 만든 문맥의 `callID`는 nil이다. 외부 변경은 수신처의 계정·작업공간 범위에서 두 값과 요청 내용을 함께 기록한다. 같은 키에 다른 입력이 오면 거부한다. 응답이 유실되면 `inspectRecovery`에서 받은 기록과 수신처의 실제 처리 결과를 대조하고 `resolveToolEffect`로 확정한다. 새 호출 ID나 서로 다른 저장소의 같은 ID까지 자동으로 중복 제거하지 않는다.

## 요청과 복구

[공개 API 예제](../Examples/AgentExample/README.md)는 `AgentDataStore.directory(url).storage`와 앱이 소유한 `ModelRuntime`을 사용한다. `Agent(modelRuntime:storage:tools:approval:)`에서 `.deferToHost`를 선택하면 앱이 저장된 요청을 확인한 후 `resolveApproval`로 결정한다. 같은 요청 ID를 다시 제출해도 종료된 세션에서 작업이 반복되지 않는다.

- 새 텍스트 대화는 `AgentManager.run(agentID:input:expectedProvider:sessionID:title:metadata:)`에 화면의 선택을 전달할 수 있다. 저장된 선택이 달라졌으면 모델을 불러오기 전에 중단한다.
- 기존 대화는 `AgentManager.send(agentID:input:to:expectedRevision:metadata:)`에 표시한 세션의 revision을 전달한다. 모델을 준비하기 전과 세션에 쓰기 권한을 얻은 뒤에 확인한다. 기존 인자 형식도 유지한다.
- [ChatGPT 실행기](../Providers/ChatGPT/TextProvider/README.md)는 대화를 현재 로그인과 연결한다. 다시 로그인한 경우 기존 대화를 자동으로 새 계정으로 보내지 않는다. 새 대화를 시작하거나, 사용자가 기존 대화의 전송 대상을 명시적으로 바꿔야 한다. [계정별 전송 조건](../Agent/RunoPackage/docs/SPEC.md#계정별-저장과-전송)을 따른다.
- 제거한 도구의 결과를 확인할 때는 `inspectRecovery`에서 원래 호출을 읽고, 앱이 외부 결과를 확인한 경우에만 `resolveToolEffect(..., continueRunning: false)`로 기록한다. 실행 재개는 별도 선택이다. [승인과 복구 계약](../Agent/RunoPackage/docs/SPEC.md#승인-대상과-실행-결과)을 따른다.

- 모델 요청이 시작된 뒤 응답을 받기 전에 중단됐고 **대기도 아직 저장되지 않은** 경우에는 일반 계속/다시 보내기를 하지 않는다. 화면이 읽은 대화의 ID와 판본을 `AgentManager.discoverInterruptedModelInvocation(agentID:sessionID:expectedRevision:)`에 전달한다. 다른 판본·조회 실패는 빈 결과가 아니다. 미확정 항목이 있으면 현재 요청 ID와 같은 판본을 사용자 선택 후 `prepareModelInvocationRecovery`에 넘긴다. 이 동작은 기존 대기를 복원할 뿐 모델 실행이나 상태 확정을 하지 않는다. `RunoView`는 복원한 대기에서 별도로 ‘응답 대기 종료’를 받는다. 종료는 외부에서 이미 일어난 일을 취소했다는 뜻이 아니다.

## 실행 접근과 소유권

`ModelRuntimeAccess`는 enum에서 struct로 바뀌었다. 기존 `.owned(runtime)`·`.borrowed(runtime)` 호출은 같은 이름의 static 함수로 유지되지만 `case .owned(let runtime)` 같은 패턴 매칭은 더 이상 컴파일되지 않는다. `access.runtime`은 수명을 제어할 수 없는 `ModelRuntimeExecution` 투영이며 예약·실행·상태 조회와 해당 run의 해제만 노출한다. runtime 전체 취소·종료는 raw `ModelRuntime`을 가진 소유자가 수행하고, `access.release()`는 owned runtime만 종료한다. `ModelRuntime`은 `ModelRuntimeExecutionSource`를 따르므로 기존처럼 초기화 인자로 직접 전달할 수 있다.

## 개인 지식

앱에서 [FolioAgentTools](../Knowledge/FolioAgentTools/README.md)를 생성해 `toolPacks`에 전달한다. 직접 `AgentManager.createAgent`를 호출할 때는 `knowledgeOwnership: .externalKnowledgeBase`를 지정한다. 공통 채팅은 개인 지식 도구가 있으면 이 값을 기본으로 사용한다. 기존 Agent의 소유권은 자동으로 변경하지 않는다.

`ToolDefinition.privateKnowledgeScopeKey`는 앱이 지정한 읽기 범위의 식별값이다. `AgentManager.requiresPrivateKnowledge`가 참이면 `providerCatalog()`는 기기 내 제공자만, `modelCatalog(providerID:)`는 도구 호출이 가능한 모델만 반환한다. 제공자 교체에 대비해 `ModelProviderRegistry`는 조회와 실행 시 실제 연결의 종류를 다시 확인한다.

## 설정 저장

`AgentManager.updateProfile(agentID:change:)`에 `AgentProfileChange`로 원래 값과 새 값을 전달한다. 문서별로 `.soul`, `.user`, `.memory`, `.response`를 선택한다. 기존 직접 설정 API도 유지한다.

```swift
let original = try await manager.user(agentID: id)
try await manager.updateProfile(agentID: id, change: .user(from: original, to: edited))
```

다른 창이 먼저 같은 파일을 바꾸면 저장을 거부한다. 이미 요청한 값이 저장되어 있으면 다시 쓰지 않는다. `flushSettings()`는 진행 중인 저장을 기다린다. `discardSettingsDraft()`는 확인을 거쳐 호출하는 명시적 초안 폐기 동작이다.

## 공통 네이티브 UI

[RunoChatUI](../UI/Chat/README.md)가 컨트롤러와 화면을 정의한다. `RunoUIIntegration`은 이 모듈을 다시 공개하고 기본 제공자와 프리셋을 추가한다. 기존 import와 기본 호출은 유지한다. 타입의 소속 모듈과 초기화 함수의 전체 서명이 달라졌으므로 기존 바이너리와 함수 참조는 다시 확인해야 한다.

`residentReleases`는 컨트롤러가 해제할 수 있는 제공자 ID와 비동기 해제 동작의 대응표다. `releaseLocalModels()`는 동시 요청을 합쳐 처리한다. `releaseError`가 있으면 해제에 성공할 때까지 모델 실행과 전환을 막는다. `knowledgeOwnership`을 명시하면 기존 Agent의 지식 소유자가 일치해야 한다.

Root `RunoUIIntegration` product가 `RunoView(controller:)`의 범용 채팅, `AgentUISettingsView(controller:destination:)`의 목적별 설정, `AgentUIConversationsView(controller:)`의 대화 기록을 제공한다. 외부 앱은 같은 View를 삽입하고 별도 채팅/설정 UI를 만들지 않는다. 기본 context·샘플 문서·문서 도구는 없다.

`AgentUISettingsDestination`은 Soul·Skills·계정/모델·USER·MEMORY·response·앱 도구 화면으로 직접 연결한다. 기존 `AgentUISettingsView(controller:)` 호출은 탐색을 포함한 평면 설정 목록을 연다. `AgentUIConversationsView(controller:)`도 탐색을 포함하여 두 View 모두 sheet에 직접 붙일 수 있다. `SkillLibrary.packageFiles(skillName:)`, `packageDocument(skillName:relativePath:)`, `savePackageDocument(_:content:)`는 실제 설치 패키지의 파일 목록·문서 읽기·검증된 사용자 문서 저장을 제공한다. `SkillPackageDocument`는 읽은 package digest를 보유하며 다른 파일이 바뀌어도 stale 저장을 거절한다. 수정 범위는 imported 사용자 패키지이고 출처가 관리하는 패키지는 읽기 전용이다.

`AgentUIController.onDevice(dataDirectory:agentID:context:knowledgeOwnership:account:server:tools:capabilities:toolPacks:reconcileEffect:)`는 같은 실제 Account를 원격 connector와 연결 조작에 사용한다. 선택형 `server`는 기본 `.kilo`이며 `nil`이면 제외한다. 무료 AI는 실제 수신처에 대한 명시적 동의를 요구한다. 기존 Manager/registry용 initializer도 있다. 앱은 namespace·scene·권한·허용 도구만 조립한다. `context`는 선택적 첨부이며 공통 화면 제목은 AI 채팅으로 유지한다. 기존 값 기반 `RunoUI`/`RunoPresentation` API는 보존한다.

[통합 예시](../UI/Integration/README.md) · [검증용 host](../Qualification/RunoConsumer/README.md) · [실행 범위](production/QUALIFICATION.md).

`AgentUIController.onDevice(...)`는 Apple·LEAP·MLX·LiteRT connector와 같은 인스턴스를 사용하는 HubModelInstaller를 조립한다. 기존 Manager를 연결할 때는 선택형 `localModels`, `modelInstaller`, `physicalMemoryBytes` 인자로 다운로드 목록·메모리 정책을 구성할 수 있다. `AgentUILocalModel.defaults(memoryBytes:)`는 고정 revision의 권장 목록이다. LEAP·MLX·LiteRT connector의 `modelID(_:)`를 사용해 설치된 revision/파일의 정확한 ID를 비교한다. `AgentUIStrings(locale:)`와 `@AgentUILocalized`는 RunoUI의 ko/en 리소스를 사용한다. 공통 View는 SwiftUI locale을 따르며 글자 확대 상한은 xxLarge다.

## 앱에서 인증한 텍스트 서비스

`GoogleInteractions.model(id:send:)` 또는 `ClaudeMessages.model(id:send:)`로 명시한 모델을 만들고 기존 `ModelRuntime`에 전달한다. 여러 번 대화할 때는 `ModelSession`을 사용한다. 앱이 전송 대상을 정하고 매 요청의 인증과 자료 전송 범위를 확인한다. [제품 선택과 전송 계약](../Providers/RemoteText/README.md)과 [네트워크 없는 예제](../Examples/RemoteTextExample/README.md)를 참고한다.

## 서버 AI·대화 전환 · 2026-12-04

선택형 `LinoProvider`는 system·도구 호출·원 ID의 결과·schema·한도·deadline을 stateless Lino 요청에 투영한다. 별도 대화·실행 owner는 없다. catalog에 확인된 기능만 선언하고 일반 HTTP 실패와 실제 producer join을 구분한다. 상세 경계와 출처는 [LinoProvider](../Providers/Lino/README.md)를 따른다.

`AgentManager.transitionProvider(agentID:sessionID:to:identity:)`는 revision·operationID를 검증해 완료된 대화의 provider/model만 전환한다. 원 메시지·도구 결과·artifact·고정 설정과 전환 출처를 보존한다. 응답이 확인된 429도 전환할 수 있지만 자동 재실행은 하지 않는다. 승인 대기·미확정 효과·실패한 drain·지원하지 않는 기록은 거절한다. `ModelClientFailure.modelFailureOutcome`의 기본값은 `.unknown`이며 `.failed`는 해당 모델 요청만의 확정 실패를 뜻한다. 도구의 외부 효과에 전파하지 않는다.

## Apple 모델

[OS별 지원 표](PACKAGING.md#지원-버전과-기능)에 따라 텍스트 입력 한도와 생성 사용량을 구분한다. `ModelTurn.usage`는 제공자가 보고한 값이다. 집계할 수 없는 요청은 `nil`을 유지한다.

### Apple 도구 제안 정책 · OS 27

`FoundationModelsProviderConnector(toolCallingMode:)`와 `AppleSystemModelProvider.makeRuntime(toolCallingMode:)`는 요청별 automatic/required/disabled generation 정책의 추가 overload다. 기존 initializer/factory 시그니처와 기본 automatic 호출을 유지한다. 정책은 실행·승인이 아니며 Runo의 기존 validator·approval·effect ledger를 우회하지 않는다. [Apple 경계](../Model/FoundationModelsBridge/ANALYSIS.md)와 [출시 기준](production/QUALIFICATION.md)을 따른다.

`LeapTextModel.default`와 `.qad`는 LFM3-1.7B QAD Q4_0를 선택한다. 기존 명시적 `.qad1_2B`와 저장된 LFM2 모델 식별자는 보존한다. LEAP Hub connector의 `inspectModel(at:artifactPath:)`는 선택한 GGUF 파일을 고정하고 기본 QAD 파일은 공식 SHA와 대조한다.
