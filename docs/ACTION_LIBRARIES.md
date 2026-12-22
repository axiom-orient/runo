# AppActions · WebActions · VoiceInput 설계와 개발 계획

**첫 인수 목표**　사용자가 “이 문서를 편집할 수 있게 열어 줘”라고만 말하거나 입력한다. 에이전트가 스스로 `editor.open`을 선택한다. 앱이 요청한 창에서 원래 문서의 편집기가 실제로 입력을 받을 수 있는지 확인한다. 에이전트는 그 관찰 결과를 받아 열렸는지, 이미 열려 있었는지, 확인이 더 필요한지 답한다. 문서 내용은 그대로 유지한다.

**현재 상태**　[발전 방향](IDENTITY_AND_EVOLUTION.md#발전-방향)을 구현 단위로 나눈 제안이다. [Runo 패키지](../Package.swift)에는 세 제품이 없다. [검증 앱의 명령](../Qualification/RunoConsumer/App/DocumentFixture.swift)은 합성 문서의 `record.replace`이고 [호출을 만드는 모델](../Qualification/RunoConsumer/App/ControlledClient.swift)은 대역이다. [스킬 편집 화면](../UI/Chat/Sources/RunoChatUI/AgentUISkillsView.swift)도 제품 문서 열기를 증명하지 않는다. 첫 소비 앱과 실제 명령은 미정이다. 아래 신규 API와 수치는 설계안과 인수 목표다. 이 계획의 실행 상태는 `NOT_RUN`이다.

## 세 패키지의 의존 방향

[SwiftPM 라이브러리 구조](https://www.swift.org/getting-started/library-swiftpm/)에 따라 패키지마다 자체 `Package.swift`, `Sources/<제품명>/`, `Tests/<제품명>Tests/`를 둔다. 각 기본 제품과 선택 제품은 독립된 타깃으로 구성한다. 세 패키지의 매니페스트에는 Runo와 나머지 두 패키지를 선언하지 않는다. Runo에도 이들에 대한 의존성을 추가하지 않는다.

| 패키지 | 기본 제품의 첫 소스와 책임 | 선택 구현과 소비 위치 |
| --- | --- | --- |
| `AppActions` | `OpenEditor.swift`에 요청·결과 값, `EditorObservation.swift`에 관찰과 판정 조건을 둔다. | 앱이 기존 Swift 명령과 상태 조회 함수를 주입한다. 화면, 문서 저장소, 사용자 권한은 앱에 남긴다. |
| `WebActions` | `WebRequest.swift`에 메시지 형식, `WebBinding.swift`에 출처·문서 수명과 입력 검사를 둔다. | 같은 패키지의 선택 제품 `WebActionsWebKit`만 WebKit과 기본 제품에 의존한다. 브라우저 등록용 JavaScript는 소유한 페이지에서 제공한다. |
| `VoiceInput` | `Capture.swift`에 녹음 수명, `Transcript.swift`에 구간 병합·최종 후보를 둔다. | 선택 제품 `VoiceInputApple`이 기본 제품과 Apple 오디오·음성 API를 연결한다. 앱이 권한 안내와 전송 정책을 정한다. |

기본 제품은 Swift 값과 필요한 Foundation 타입만 사용한다. 화면 객체와 네이티브 핸들을 경계 밖으로 보내지 않는다. 앱의 조립 코드만 필요한 제품을 함께 가져온다. 예를 들어 웹 입력을 Swift 명령으로 바꾸는 코드는 앱에 있고, 음성 메모 앱은 `VoiceInput`에 자체 인식기 또는 `VoiceInputApple`을 연결한다. Runo와 연결할 때도 앱의 어댑터만 [Runo 도구 계약](../Agent/RunoPackage/Sources/Runo/Tools/AgentTool.swift)을 안다.

첫 앱 안에서 경계를 먼저 구현한다. 둘째 앱에서 동일한 입력·결과·실패 의미가 확인된 부분만 패키지별로 추출한다. 독립 저장소·버전·최소 OS는 소비 앱 요구를 확인한 뒤 결정한다. 공통 실행기, 승인 저장소, 범용 명령 레지스트리, 상위 통합 제품은 만들지 않는다.

| 결정할 사항 | 최종 책임 |
| --- | --- |
| 발화가 끝났는가 | VoiceInput이 인식 종료와 최종 후보를 확정한다. 전송 여부는 앱이 결정한다. |
| 웹 요청이 현재 문서에 속하는가 | WebActions는 호스트에서 받은 실제 출처·프레임·문서 세대와 요청을 대조한다. |
| 이 사용자가 이 대상에 실행할 수 있는가 | 앱이 권한과 유효한 대상을 결정한다. Runo는 에이전트 호출에 대한 사용자의 승인·거절 결정을 기록한다. |
| 실제로 무엇이 바뀌었는가 | 명령을 소유한 앱 또는 페이지가 상태를 읽는다. 네이티브 명령은 AppActions가 그 관찰을 요청과 대조한다. |
| 에이전트가 무엇을 이어갈 수 있는가 | Runo가 세션과 효과 원장을 관리한다. 호스트가 실제 관찰을 제공하고 원 요청을 확인할 수 있을 때만 복구를 진행한다. |

## AppActions

### 요청 한 건과 관찰 한 건

앱은 두 진입점에서 같은 `open`을 호출한다. 버튼에서는 앱이 직접 요청을 만들고, 에이전트 경로에서는 호스트가 승인할 호출과 해당 요청을 연결한다. `AppActions`는 주입받은 접수·관찰 함수를 호출하고 요청과 관찰의 일치 여부를 판정한다. 관찰 기한은 앱이 정한다.

| 제안 계약 | 의미 |
| --- | --- |
| `OpenEditorRequest` | 앱의 불투명한 `requestID`와 `sceneID`, `documentID`, `expectedRevision`, `selectionGeneration`을 고정한다. 사용자·작업 공간 범위는 호스트가 소유한다. |
| `open(_ request: OpenEditorRequest) async -> OpenEditorOutcome` | 앱의 기존 열기 명령을 최대 한 번 접수한다. 아래 결과표에 따라 관찰 또는 중단 사유를 반환한다. |
| `observation(for requestID: RequestID) async -> ObservationLookup` | 읽기 전용이다. `found(observation)`, `pending`, `missing`, `unavailable`을 내부에서 구분한다. 권한이 없으면 호출자에게 기록 존재 여부를 노출하지 않는다. |
| `EditorObservation` | 요청 ID, 실제 scene·문서·판본, 편집기 인스턴스와 수, 표시 여부, 편집 입력 활성 여부, 관찰 세대를 담는다. 호스트 내부에서만 원본 식별자를 쓴다. |

1. **대상을 고정한다.** 입력을 받을 때 앱이 선택을 보관한다. 한 세션에서 어느 사용자 입력에 속한 호출인지 유일하게 확인할 수 있는 요청 한 건부터 지원한다. 선택이 없거나 여러 입력이 섞이면 실행을 보류한다. 같은 문서로 돌아와도 선택 세대가 바뀌었다면 기존 결정을 재사용하지 않는다.
2. **실행 직전에 대조한다.** 호스트는 문서 접근권·편집 가능 여부, 창과 판본, 정책 철회, 미저장 초안과 포커스 영향을 확인한다. 확인을 위해 대기했다면 다시 대조한다. 앱의 `@MainActor`에서 마지막 검사와 명령 접수 사이에 `await`를 두지 않는다. 실제 화면 전환이 비동기라면 반영 직전에도 요청 세대를 검사한다.
3. **중복 창을 막는다.** 같은 대상의 전환이 진행 중이면 앱의 기존 전환을 관찰하며 두 번째 전환을 시작하지 않는다. 이미 열려 있으면 현재 창·문서·판본과 편집 입력을 다시 확인한다. 새 요청이 과거의 성공 영수증을 그대로 받지 않게 한다.
4. **앱에서 결과를 읽는다.** 명령 반환이나 라우팅 요청만으로 성공 처리하지 않는다. 해당 요청이 만든 전환 또는 기존 편집기 재사용과 연결된 표시 완료 뒤, 실제 표시 문서와 입력 가능 상태를 별도로 읽는다. 대상 불일치·중단·기한 만료 시 시작 여부를 구분한다. 늦은 완료는 원 요청에만 남긴다.

## Runo 어댑터

### 에이전트의 선택과 응답

호스트는 [Agent](../Agent/RunoPackage/Sources/Runo/Public/Agent.swift)의 `discoverTools`와 `toolContract`로 등록 계약을 확인하고 현재 선택 상태를 별도로 제공한다. 예를 들어 `ready`, `selectionRequired`, `unavailable`과 허용된 이유만 전달한다. 사람은 기존 버튼을 쓰거나 요청 대상·창 전환 영향을 보고 승인·거절·중단할 수 있다.

| 순서 | 호스트와 Runo의 연결 |
| --- | --- |
| 등록 | 앱 조립 시 `AgentTool(definition:handler:)`을 직접 또는 `ToolPack`으로 한 번 등록한다. `editor.open`은 화면 효과가 있는 `.mutation`이다. 첫 경로는 `.requireApproval`과 `.deferToHost`를 쓴다. [ToolSchema.object](../Model/LanguageModelCore/Sources/LanguageModelCore/Schema/ToolSchema+Containers.swift)에 `properties: [:]`와 `additionalProperties: false`를 지정해 빈 객체만 허용한다. [호출 검사](../Agent/RunoPackage/Sources/RunoExecution/Tools/ToolCallValidator.swift)에서 대상·경로·권한 필드를 거부한다. |
| 승인 | [실행 루프](../Agent/RunoPackage/Sources/RunoExecution/AgentLoop/AgentLoopToolProcessor.swift)는 승인과 원장 시작 기록 뒤에 핸들러를 호출한다. 그 전에 `pendingApproval`의 세션·정의·인수와 고정한 선택을 대조하고 `toolCall.id`를 앱 요청에 연결한다. [승인 재개](../Agent/RunoPackage/Sources/RunoExecution/Coordinator/SessionCoordinator+ApprovalWaits.swift)는 곧바로 실행으로 이어질 수 있다. 연결을 마친 뒤에만 `resolveApproval`의 `requestID`에 승인 요청의 `id`를 전달한다. |
| 거절 | 모델이 만든 요청은 거절 뒤에도 [실행 루프가 이어질 수 있다](../Agent/RunoPackage/Sources/RunoExecution/Coordinator/SessionCoordinator+ApprovalWaits.swift). 호스트는 `resolveApproval`로 거절을 전달하기 전에 해당 입력에서 같은 동작을 다시 실행하지 못하도록 막는다. 같은 입력에서 새 호출 ID로 재요청해도 실행하지 않는다. |
| 실행 | 전체 핸들러에서 [문맥](../Agent/RunoPackage/Sources/RunoDomain/Contracts/ToolContext.swift)의 `sessionID`와 `callID`, 실제 `call.id`와 고정한 요청을 대조한다. ID가 없거나 연결이 유실되면 중단한다. JSON 편의 생성자는 인수만 전달하므로 이 경로에 쓰지 않는다. |
| 응답 | 핸들러가 반환하는 `ToolResult`에는 원래 `callID`와 `toolName`을 쓴다. 모델이 받은 결과와 앱이 표시하는 관찰 상태를 각각 확인한다. |

모델이 선택할 호출과 앱 관찰 후 반환할 출력 예시다. `requestRef`와 `targetRef`는 해당 범위의 불투명한 참조다. 참조 자체로 권한을 부여하지 않는다.

```json
{"name":"editor.open","arguments":{}}
```

```json
{"requestRef":"r7","status":"opened","targetRef":"t3","revision":"4","visible":true,"editable":true,"next":"done"}
```

[ToolResult.renderedContent](../Agent/RunoPackage/Sources/RunoDomain/Contracts/ToolContracts.swift)는 출력에 문자열 `content`가 있으면 그 문자열을 우선한다. [도구 메시지](../Agent/RunoPackage/Sources/RunoExecution/AgentLoop/AgentLoopPolicies.swift)에 분기 정보가 남도록 예시처럼 `content`를 생략하고 필요한 값만 담는다. 공급자가 모델에 전달한 내용까지 인수 시 확인한다.

### 결과 판정

원 요청에 연결된 증거로 한 가지 결과만 선택한다. 승인 거절처럼 핸들러에 도달하지 않은 경우는 호스트가 같은 기준으로 표시한다. 최종 관찰은 전환이 끝난 시점의 상태다. 로딩 중이거나 다른 요청의 화면만 보인다면 아직 판정할 수 없다.

| `OpenEditorOutcome` | 상호 배타적인 판정 조건 | 에이전트 경로의 처리 |
| --- | --- | --- |
| `blocked(reason)` | 실행 전 거절·선택 변경 등으로 효과가 없음을 확인했다. | 선택이 필요하면 재선택을 안내하고 거절이면 멈춘다. 승인 단계에서 거절하면 핸들러를 호출하지 않는다. 핸들러 안에서 미실행을 입증했을 때만 [EffectFailure.definiteFailure](../Agent/RunoPackage/Sources/RunoDomain/Values/EffectFailure.swift)를 던진다. |
| `unconfirmed(requestID)` | 실행 여부 또는 최종 결과를 확정할 수 없다. 목표를 충족했어도 새로 열었는지 재사용했는지 구별할 수 없으면 이 상태로 둔다. | `EffectFailure.outcomeUnknown`으로 진행을 멈춘다. 호스트가 원 요청을 조회하며 자동 재실행하지 않는다. |
| `failed(reason, evidence)` | 실행 결과가 확정됐으나 다른 문서·중복 창·읽기 전용 등으로 목표를 충족하지 못했다. | 앱이 실제 영향을 기록한다. `ToolResult`에 `isError`를 켜고 출력에 `{"status":"failed","next":"stop"}`을 담는다. 호스트는 추가 동작을 차단한다. 다른 문서의 정보는 반환하지 않는다. |
| `alreadyOpen(evidence)` | 대상·판본·창이 일치하는 편집기 1개가 표시되고 입력 가능하다. 이 요청은 기존 화면을 재사용했다. | 기존 화면을 확인했다고 답한다. |
| `opened(evidence)` | 같은 성공 조건을 충족하고 이 요청으로 새 편집기 1개가 열렸다. | 열었다고 답하고 종료한다. 저장 권한을 이어받지 않는다. |

[실행 루프](../Agent/RunoPackage/Sources/RunoExecution/AgentLoop/AgentLoopToolProcessor.swift)는 오류 표시가 있어도 정상 반환된 도구 결과를 [완료 영수증](../Agent/RunoPackage/Sources/RunoExecution/Tools/ToolEffectLedgerPolicy.swift)으로 기록할 수 있다. 원장의 `.completed`는 결과가 기록됐다는 뜻이다. 앱 목표 달성은 위 `opened`와 `alreadyOpen`으로만 판단한다. 결과 게시 중 오류가 나면 원장을 다시 읽는다.

### 원 요청 조회와 복구

호스트는 기존 제품 저장 경로에서 요청과 관찰을 연결한다. 저장소·사용자 범위, 세션과 호출 ID의 원래 바이트, 명령과 입력, 고정한 대상, 접수 여부와 관찰 결과가 대조 대상이다. 재시작 복구를 제공하려면 실행 전에 연결을 보존해야 한다. 메모리에만 있던 연결을 잃으면 현재 화면으로 복원하지 않는다. Runo는 세션·승인·효과 기록을 계속 소유한다.

1. 같은 세션·호출 ID가 돌아오면 `toolEffect(sessionID:callID:)`와 `observation(for:)`를 조회한다. 동일 키에 다른 대상·입력이 붙으면 충돌로 막는다. 도구 재등록·호출 재제출 검사는 기존 SDK에 맡긴다. 새 ID도 동일 대상에 미확정 작업이 남아 있으면 자동 실행하지 않는다.
2. `inspectRecovery`로 [미해결 호출](../Agent/RunoPackage/Sources/Runo/Public/AgentRecovery.swift)을 확인한다. 목록에 없는 과거 호출은 영수증을 직접 조회한다. `replayable`은 기록된 결과만 사용한다. `executable`은 원래 승인·대상·미실행 근거를 다시 확인한다. `invalid`나 읽기 전용 세션은 진행하지 않는다. 영수증 부재만으로 미실행을 단정하지 않는다.
3. [조정 가능 조건](../Agent/RunoPackage/Sources/RunoExecution/Recovery/ToolEffectRecovery.swift)은 실행 중·실패 세션에 남은 `reconciliationRequired` 변경 호출과 `.started` 또는 `.failed` 영수증이다. 호스트가 원 결과를 입증하면 `resolveToolEffect(..., continueRunning: false)`에 같은 ID와 이름의 `.completed(ToolResult)` 또는 확정 실패인 `.failed(reason)`을 전달한다. 증거가 없으면 미확정으로 둔다. 재개 시 과거 결과와 현재 화면을 구분한다.

[관리형 세션](../Agent/RunoPackage/Sources/RunoManager/ManagedAgentAssembler.swift)은 등록한 도구 정의를 고정한다. 기능을 끌 때 기존 세션은 실행 직전에 차단하고 원 요청 조회를 유지한다. 정의를 바꾸거나 제거하는 일은 새 세션에서만 한다.

## WebActions

기존 청사진의 세 웹 경로 중 WKWebView는 명령 소유자에 따라 두 방향으로 나눈다. 한 요청은 한쪽에서만 실행한다. 아래 Swift 메시지 형식은 앱이 관리하는 브리지에만 적용한다.

| Swift 계약 제안 | 경계 |
| --- | --- |
| `WebRequest<Input>` | 버전·메시지 ID·허용한 동작명·타입이 정해진 입력만 전달한다. 예를 들어 `{"v":1,"requestID":"w7","action":"editor.open","input":{}}`을 받는다. 메시지 ID는 해당 문서 안의 응답 연결에만 쓴다. |
| `WebBinding` | 호스트가 웹뷰 ID, 실제 출처, 주 프레임 여부, 문서 세대, 도구 정의 판본을 고정한다. 페이지가 보낸 값을 신뢰하지 않는다. |
| `validate(_:against:)` | 허용 목록과 메시지 크기·버전·스키마를 검사한다. 통과한 요청만 앱이 호스트 요청에 연결한다. 메시지가 중복되면 원 결과를 찾고 같은 ID의 다른 입력은 거부한다. |
| `WebOutcome<Evidence>` | 실행 전에는 `blocked` 또는 `expired`, 실행 뒤에는 `observed(evidence)` 또는 `unconfirmed`를 반환한다. `observed`에도 목표 불일치가 포함될 수 있으므로 [결과 판정](#결과-판정)을 적용한다. 원 메시지의 응답은 한 번만 끝낸다. |

| 진입점 → 명령 소유자 | 실행과 별도 관찰 |
| --- | --- |
| 소유한 WKWebView → 앱 | [메시지와 응답](https://developer.apple.com/videos/play/wwdc2020/10188/)을 연결한다. 앱이 현재 선택과 권한을 대조한 뒤 버튼과 같은 Swift 명령을 호출한다. 실제 네이티브 편집기를 읽는다. |
| 앱의 에이전트 → 소유한 WKWebView | 승인한 요청을 고정된 웹 함수에 구조화된 인수로 전달한다. 호출 응답과 별도로 페이지에서 활성 문서와 편집 상태를 읽는다. 요청·문서 세대·대상·판본을 대조해 원 호출에 결과를 돌려준다. |
| 브라우저 에이전트 → 소유한 페이지 | 페이지가 WebMCP 도구를 등록한다. 에이전트가 실제 도구를 발견·선택하고 웹 버튼과 같은 JavaScript 함수를 실행하는지 확인한다. 웹 편집기에서 결과를 대조한다. 일반 브라우저에는 페이지 측 구현이 필요하다. |
| Runo → 외부 웹 도구 | 실제 수요와 지원 호스트가 있을 때만 도입한다. 발견한 도구를 허용 목록으로 좁혀 새 세션의 고정 계약에 연결한다. 설명·응답은 외부 데이터다. 앱 브리지·세션·자격을 제공하지 않는다. 독립 관찰이 불가능하면 미확정으로 남긴다. |

**WKWebView 수명**　`@MainActor`에서 실제 웹뷰, `frameInfo.isMainFrame`과 `securityOrigin`의 스킴·호스트·포트를 대조한다. 승인에 바인딩·정규화한 입력·대상·판본을 묶고 실행 직전에 다시 검사한다. 탐색 시작·같은 URL 재로딩·웹 프로세스 종료·브리지 분리 시 이전 세대와 대기 승인을 폐기한다. 같은 페이지 안에서 대상이 바뀌어도 다시 대조한다. 실행 전 만료와 실행 뒤 결과 유실을 구분하며 이전 응답은 새 문서에 전달하지 않는다.

**WebMCP 수명**　[커뮤니티 초안](https://webmachinelearning.github.io/webmcp/)과 [Chrome 구현 기록](https://developer.chrome.com/docs/ai/webmcp/updates)의 등록 API가 다르다. 브라우저별로 등록·발견·실행 기능을 각각 확인한다. 미지원, 준비 중, 준비 완료 후 도구 0개, 사용 가능을 구별한다. 경로가 바뀌면 이전 등록을 해제한다. 실행 중인 호출은 별도로 취소하고 이미 발생한 효과는 원 요청으로 조회한다. [폴리필 등록](https://github.com/webmachinelearning/webmcp/blob/main/implementation-status.md)만으로 브라우저 에이전트 연결을 인정하지 않는다.

브라우저별 등록·발견 API와 [현재 웹 제품의 범위](IDENTITY_AND_EVOLUTION.md#웹에서-도구를-제공하고-사용하는-세-경로)를 기준으로 지원 조합을 기록한다. WKWebView 브리지, WebMCP, HTTP 기반 MCP는 각각 따로 판정한다. 임의 스크립트 실행이나 좌표 클릭으로 미지원을 우회하지 않는다.

## VoiceInput

**첫 경로**　한 번 녹음한 한 발화를 앱의 기존 텍스트 입력으로 돌려준다. 녹음 종료, 확정문 전송, 앱 동작 승인은 별도 결정이다. 기존 [speech.transcribeAudio](../Agent/RunoPackage/Sources/RunoTools/Speech/SpeechTranscriptionToolPack.swift)는 파일을 입력받는다. 실시간 마이크 수명은 새 패키지가 담당한다.

| Swift 계약 제안 | 동작과 종료 조건 |
| --- | --- |
| `availability(locale:)` | 지원 OS·기기·언어·로컬 설치, 마이크 권한, 입력 경로와 형식을 구분해 반환한다. 권한 요청이 필요한 경우 앱이 이유를 안내한다. 이용할 수 없으면 키보드를 제공한다. |
| `start(locale:) async throws -> Capture` | 한 번에 한 캡처를 연다. 앱이 오디오 세션을 관리한다면 입력을 빌린다. 중복 시작은 거절한다. 앱은 시작 시 선택과 사용자 범위를 고정한다. |
| `Capture.events` | `captureID`, `utteranceID`, `sequence`로 현재 이벤트를 구분한다. 중간 전사는 표시만 한다. 구간별 확정 결과는 시간 범위로 대체·병합한다. |
| `finish() async throws -> FinalTranscript` | 새 입력을 닫고 마지막 구간과 인식기 종료를 기다린다. 비어 있지 않은 발화 전체를 최종 후보 한 건으로 만든다. 여러 번 호출해도 같은 종료 작업을 기다린다. |
| `cancel() async throws` | 진행 중인 캡처를 무효화하고 입력 중지와 인식기 종료를 기다린다. 종료 확인에 실패하면 오류를 반환하고 새 캡처를 막는다. |

**인식 종료**　[Apple의 SpeechAnalyzer 설명](https://developer.apple.com/videos/play/wwdc2025/277/)에 따라 같은 시간 구간의 임시 결과를 교체한다. `isFinal`은 해당 구간의 확정이다. 전체 후보는 입력을 닫고 `finalizeAndFinishThroughEndOfInput()`과 결과 스트림 소비가 모두 끝난 뒤에만 만든다. 결과 수신은 입력 처리와 병행한다. [기기 내 인식 정책](IDENTITY_AND_EVOLUTION.md#음성-구현과-외부-소스-선택)에 따라 언어 지원과 설치 여부를 따로 확인한다. 자동 설치·외부 전환은 하지 않는다.

**취소와 인계**　캡처는 최종 후보 반환·취소·실패 중 하나로 한 번만 끝난다. 후보 반환 전 취소가 접수되면 진행 중인 `finish`도 후보를 넘기지 않는다. 통화·입력 경로 변경·권한 철회·시간 초과 때 늦은 전사를 폐기한다. 직접 획득한 자원만 해제한다. 후보 반환 뒤에는 앱이 수정·폐기·전송을 맡는다. 전송 직전에 사용자와 선택을 다시 대조한다.

**기존 Runo 세션에 전송**　발화 ID마다 고정한 `operationID` 한 개와 세션의 `expectedRevision`을 [queue](../Agent/RunoPackage/Sources/Runo/Public/Agent.swift)에 전달한다. [세션 대기 중](../Agent/RunoPackage/Sources/RunoDomain/Values/SessionReducer.swift)에는 입력을 추가하지 않는다. [입력 접수](../Agent/RunoPackage/Sources/RunoExecution/Coordinator/SessionCoordinator+DurableCommands.swift)는 중복 ID와 낡은 판본을 거부한다. 거부 시 후보를 보존하고 자동 재전송하지 않는다. 문서 판본·발화 ID·입력 접수 ID·도구 호출 ID는 각각 별개다. 접수 후에만 `resume(sessionID:)`을 호출하고 같은 입력에 `send`를 병행하지 않는다.

앱이 `queue`에 불투명한 입력 참조를 메시지 메타데이터로 함께 전달한다. 응답 유실 시 `session(id:)`에서 해당 참조를 확인한다. 접수가 불명확하면 재전송과 자동 재개를 보류한다. 전송 뒤에는 입력 철회와 실행 중단을 구분한다. 모델 응답·승인 대기 중에도 중단을 제공하고 시작한 효과는 원 호출로 조회한다. 잠금 화면과 진단 기록에는 전사·문서명을 남기지 않는다.

## 개발 순서와 인수 기준

첫 작업은 **실제 소비 앱에서 기존 열기 버튼, 해당 버튼의 도메인 함수, 표시 후 편집 가능 상태를 읽는 지점**을 파일과 심벌로 특정하는 일이다. 앱 소유자가 이 세 곳과 문서 쓰기 횟수를 확인할 경로를 정할 때까지 제품 연결은 미확인으로 둔다. 별도 샘플 화면으로 대신하지 않는다.

| 단계와 담당 | 개발 단위 | 다음 단계로 넘어갈 근거 |
| --- | --- | --- |
| 1 · 앱 | 버튼에서 기존 명령과 관찰을 `AppActions` 경계로 연결한다. Runo와 모델 없이 직접 호출한다. | 지정한 창에 올바른 판본의 편집기 1개, 입력 가능, 다른 대상·중복·문서 쓰기 각 0건이다. 이 조건을 모든 열기 경로에 적용한다. |
| 2 · Runo 어댑터 | [실행 중인 세션](../Agent/RunoPackage/Sources/RunoExecution/Coordinator/SessionCoordinator+Run.swift)에 `executeTool(_:in:)`으로 고정 호출을 넣는다. | 승인 전과 거절 후 효과 0건이다. 승인해 실행한 호출은 원장과 앱 관찰을 대조한다. 승인 거절은 결정 기록을 확인한다. |
| 3 · 실제 에이전트 | 도구를 지원하는 모델에 자연어만 입력한다. 도구명·호출 순서·인수를 강제하지 않는다. | 모델이 `editor.open {}`을 선택한다. 앱 관찰 → 원 호출의 도구 메시지 → 다음 모델 입력 → 최종 답변의 상태가 일치한다. |
| 4a · 웹 호스트 | [웹 진입점](#webactions) 중 실제 제공하는 경로를 각각 확인한다. | 명령 소유자의 실제 편집기를 읽는다. 에이전트 경로는 3단계처럼 도구 선택과 결과 수신까지 확인한다. |
| 4b · 음성 호스트 | 독립 전사와 취소를 확인한 뒤 확정문을 3단계 입력으로 연결한다. | 여러 구간이 한 발화의 최종문 1건과 텍스트 입력 1건으로 이어진다. 3단계와 같은 앱 결과를 확인한다. |
| 5 · 앱 저장 담당 | 초안 차이를 표시하고 해당 내용만 명시적으로 승인받는다. 쓰기와 동일한 처리 단위 안에서 권한·대상·판본을 대조한다. | 저장 1회 후 다시 연 내용·새 판본이 승인본과 일치한다. 응답 유실 때 원 영수증과 저장 결과를 대조하며 추가 쓰기 0건이다. |
| 6 · 패키지별 담당 | 둘째 앱에서 반복된 계약만 추출한다. 패키지마다 기본 제품만 선택한 SwiftPM 소비자와 필요한 선택 제품 조합을 구분한다. | 의존성 해석 결과에 Runo와 다른 두 패키지가 없다. 별도로 빌드·링크와 공개 API 직접 사용을 확인한다. 호스트 재연결 후에도 해당 경로의 관찰과 실패 의미가 같다. |

**의존 순서**　1 → 2 → 3이 에이전트의 기본 경로다. 4a와 4b는 3에서 각각 분기한다. 저장은 열기와 별도 효과이며 웹·음성을 선행 조건으로 두지 않는다. 6은 각 패키지의 실제 반복 수요에 따라 진행한다. 외부 프로세스 소비자가 확인될 때만 CLI·MCP 연결을 검토한다.

### 반례별 인수 기준

| 조건 | 기대하는 관찰 |
| --- | --- |
| 빈 객체 이외의 인수, 동명 문서로 변경, 창·판본 변경, 권한 철회, 선택을 바꿨다가 복귀 | 접수 전 차단한다. 잘못된 입력으로 열린 화면은 0개다. |
| 같은 호출 재전송, 다른 ID로 이미 열린 문서 재요청 | 전자는 원 결과만 조회한다. 후자는 현재 화면을 다시 읽어 편집기 1개를 유지한다. 두 경우 모두 새 화면 0개다. |
| 접수 뒤 응답 유실·앱 재시작·취소와 완료의 경합 | 원 요청만 대조한다. 자동 재실행과 새 선택에 대한 이전 결과 반영은 0회다. |
| 최종적으로 잘못된 문서·읽기 전용·중복 창을 확인 | `failed`로 기록하며 성공 보고 0건이어야 한다. 실제 오작동이 발생한 경로는 인수 실패다. |
| 외부 프레임·허용되지 않은 출처·승인 중 탐색·동일 URL 재로딩 | 실행 전이면 실행 0회다. 실행 뒤 탐색한 경우 새 문서에 이전 응답을 전달한 횟수는 0회다. |
| 중간 전사·빈 결과·전송 전 취소·통화·경로 변경·종료 중복 | 무효화된 발화의 입력은 0건이다. 정상 발화에서 종료가 중복돼도 추가 전송은 0건이다. |
| 앱은 실패 또는 미확정인데 모델이 성공으로 답함 | 인수 실패다. 앱 관찰·도구 메시지·모델 입력·최종 답변 중 첫 불일치 지점을 남긴다. |

**증거 기록.** 같은 초기 상태에서 버튼, 고정 호출, 실제 모델, 웹, 음성을 각각 구분한다. 대상 앱·패키지 판본, OS와 해당 모델·브라우저, 가명화한 요청 연결값, 선택한 도구·인수, 승인 결정, 접수·표시·응답 시점, 실제 편집기 수와 문서 쓰기 수를 기록한다. 명령 결과와 독립적으로 앱의 표시 상태와 저장 계층을 읽는다. 원장 기록은 문서 쓰기에 포함하지 않는다. 대역 통과, 제품 동작, [Runo 출시 판정](production/QUALIFICATION.md)은 별도로 관리한다.
