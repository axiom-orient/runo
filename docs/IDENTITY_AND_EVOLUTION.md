# Runo — 정체성과 발전 원칙

## 정체성

Runo는 **모바일 우선 Swift 라이브러리**다. macOS에서도 사용할 수 있다. 공통 모델 계약과 명시적 실행 수명 위에서 모델·Agent·지식을 조립하는 독립 SDK/선택 adapter의 소스 묶음이며, 필요한 concrete product만 소비한다.

caller는 앱 개발자와 외부 Swift package다. 핵심 가치는 모델 실행, 대화 기록, Agent 승인·효과 원장, 지식 정본, vendor I/O의 소유권을 구분하면서 함께 사용할 수 있게 하는 것이다. Host는 provider/계정/저장 위치/권한/수명/선택 기능을 명시한다.

Runo는 durable execution, ASK는 source/evidence/approved knowledge, ASKTutor는 학습 domain이다. 모델 대화만 필요한 앱은 Agent/ASK 없이 ModelRuntime 또는 NativeLanguageModels를 사용한다. 앱의 원문·허용된 동작·권한·scene은 소비 앱이 소유하며 전역 라우팅이나 작업 스케줄을 강제하지 않는다.

## 변하면 안 되는 것

공통 request/event/schema 의미와 명시된 public contract를 보존한다. 허용된 과거 이름 변경은 [API_MAPPING](API.md)이 소유하며 임의 호환 wrapper를 만들지 않는다.

같은 material state/decision의 authoritative owner는 하나다. 실행 승인·원격 수행·local producer 종료·durable commit·resource release를 구분한다. 실패·취소·unknown outcome을 성공이나 안전한 자동 재시도로 바꾸지 않는다. borrowed resource를 해제하지 않고 승인되지 않은 mutation을 실행하지 않는다.

대화의 미확정 입력을 committed history로 노출하지 않는다. source identity/version/hash, knowledge receipt/journal과 Agent effect 기록을 보존한다. 파생 cache/projection은 정본이 아니다. runtime prompts/resources/skills와 LICENSE/NOTICE를 기능과 함께 보존한다.

## 변경 가능한 것

동일 public 의미·오류·권한·데이터 보존 조건을 지키면서 provider, 내부 상태 표현, 저장 메커니즘, UI, adapter, package 배치를 교체하거나 단순화할 수 있다. 구체 SDK는 core에 침투하지 않는다.

기존 API 이행은 실제 consumer와 capability parity를 검토한 명시적 결정이 필요하다. source package 분리와 독립 원격 배포는 다르며 version/URL/lockfile 계약은 별도 확정한다. 이 허용 범위는 새 기능·대규모 재설계의 자동 작업 권한이 아니다.

## 발전 방향

더 많은 계층보다 정확한 계약과 실제 효과의 관찰 가능성을 우선한다. 모델 선택→실행→종료, 승인→효과→증거, 원본→지식→파생 결과의 경계를 개선한다.

공통 core는 작게 유지하고 native provider·이미지·MCP·ASK/Agent 연결은 선택 adapter로 발전시킨다. 검증되지 않은 추상화보다 실제 consumer의 필요와 실행 증거를 우선한다. 전역 manager/server가 아니라 명시적 host composition으로 독립성과 연동을 함께 지킨다.

### 독립 SDK와 소비 제품의 역할

**결정**　Runo는 독립 Swift SDK로 유지한다. 기능 라이브러리의 주 사용자는 에이전트다. 첫 목표는 사람이 앱에서 “이 문서를 열어 줘”라고 요청했을 때, 선택한 문서의 편집기가 한 번 열리고 원문은 그대로 남는 것이다. 앱이 필요한 구현을 빌드 시점에 조립한다. Runo의 실행 코어는 특정 호스트, Aco 구현, Stardive, 음성 엔진, WebKit을 필수로 참조하지 않는다.

| 단위 | 맡을 일과 연결 방향 |
| --- | --- |
| 소비 앱 | 선택한 scene·문서·판본을 요청에 연결하고 접근 권한을 확인한다. 화면 이동과 저장은 기존 앱 명령으로 수행한다. 앱이 실제로 무엇을 표시하거나 저장했는지 원 요청별로 확인할 수 있게 한다. |
| Runo | 앱이 등록한 도구를 한 실행 루프에서 호출한다. Agent 세션, 승인 결정, 효과 원장과 복구를 관리한다. 모델과는 공급자에 독립적인 요청·이벤트 계약으로 통신한다. |
| Aco (AppleLocalAI) | 별도 모델 서빙 SDK로 유지한다. 현재 검토 대상은 Apple Intelligence를 쓰는 Apple 시스템 모델 경로다. 단순 대화는 앱이 Aco를 직접 쓸 수 있다. Agent가 필요하면 호스트가 기존 LanguageModel 계약 뒤에 모델 구현을 주입하는 방안을 검토한다. |
| Stardive | 독립 프로젝트로 유지한다. 음성이 필요할 때 앱의 입력 처리에 필요한 소스와 해당 테스트만 선별한다. 앱 제어는 호스트의 기존 명령을 사용한다. |
| ASK·ASKTutor | ASK는 출처·근거·승인된 지식과 그 영수증을, ASKTutor는 학습 기능을 계속 소유한다. 앱 문서의 저장 결과는 해당 앱에서 확인한다. |

호스트가 공급자 선택·계정 사용·접근 정책을 정하고 Runo의 기존 provider와 계정 모듈이 각자 맡은 연결과 인증 수명을 관리한다. Aco의 Apple 네이티브 세션을 연결한다면 모델의 대화 기록과 도구 호출이 Agent의 승인·실행을 중복하거나 우회하지 않는지 먼저 확인한다. 다른 모델 선택지는 그 조건을 만족할 때 검토한다. 별도 라우터나 이전 Aco 호환 API를 추가하지 않는다.

제품별 컴파일·링크 범위와 [SwiftPM 의존성 해석 범위](PACKAGING.md)는 구분한다. 루트에서 일부 제품만 선택해도 공통 의존성을 내려받을 수 있다. 독립 SDK라는 결정은 별도 저장소 배포, 배포용 CLI 제공 또는 의존성 다운로드 분리까지 보장하지 않는다.

### 현재 SDK가 제공하는 연결

[공개 태그 v0.3.0](https://github.com/axiom-orient/runo/tree/v0.3.0)과 통합 커밋 `c486cf5`의 아래 호출 경로는 같다. 호스트는 빌드 시 선택한 [AgentTool(definition:handler:)](../Agent/RunoPackage/Sources/Runo/Tools/AgentTool.swift)을 앱 조립 시 `tools`에 직접 넣거나 [ToolPack](../Agent/RunoPackage/Sources/RunoDomain/Contracts/RuntimeProtocols.swift)으로 한 번 등록한다. JSON 편의 생성자는 인수만 전달한다. 전체 생성자는 호출과 문맥을 받는다. [실행 루프](../Agent/RunoPackage/Sources/RunoExecution/AgentLoop/AgentLoopToolProcessor.swift)는 [ToolExecutionContext.callID](../Agent/RunoPackage/Sources/RunoDomain/Contracts/ToolContext.swift)에 `call.id`를 넣는다. 호스트가 직접 만든 문맥에서는 nil이다.

[관리형 세션](../Agent/RunoPackage/Sources/RunoManager/ManagedAgentAssembler.swift)은 고정된 도구 정의가 달라지면 실행을 막는다. 구성 변경은 새 세션부터 적용한다. 기존 세션에서 권한을 철회할 때는 정의를 유지하고 호스트가 실행 직전에 차단한다. 도구 중복 등록 검사와 같은 세션의 호출 ID 재제출 방지는 SDK에 맡긴다.

[Agent](../Agent/RunoPackage/Sources/Runo/Public/Agent.swift)와 [ManagedAgent](../Agent/RunoPackage/Sources/RunoManager/ManagedAgent.swift)는 `toolEffect`와 `inspectRecovery`를 제공한다. [저장소](../Agent/RunoPackage/Sources/RunoStore/Policies/StorePolicies.swift)와 [영수증 조회](../Agent/RunoPackage/Sources/RunoExecution/Tools/ToolEffectLedger.swift)는 빈 키와 공백뿐인 키를 거부하고 원본 키를 보존한다. 조회 결과의 세션과 호출 ID는 요청의 UTF-8 바이트와 일치해야 한다. 도구 영수증과 앱에서 실제로 관찰한 결과를 함께 대조한다.

### 독립 라이브러리와 첫 두 진입점

**설계 제안**　[앱 제어와 음성 설계](ACTION_LIBRARIES.md)를 적용할 때 먼저 에이전트가 화면을 보지 않고도 가능한 행동을 찾고, 실행 결과를 판단하고, 중단한 요청을 이어 갈 수 있도록 설계한다. 사람은 같은 기능을 직접 쓰거나 에이전트의 요청을 검토한다. 아래 명령과 결과는 소비 앱에 제안하는 계약이다. `editor.open`은 Runo 내장 도구가 아니다.

| 단위 | 입력과 책임 | 결과와 실패 처리 |
| --- | --- | --- |
| `AppActions` | 호스트가 확정한 대상과 요청 ID를 타입으로 표현한다. 기존 Swift 명령을 직접 호출한다. Runo·모델·SwiftUI·WebKit·마이크에 의존하지 않는다. | 호스트의 표시 결과 또는 거절·대상 변경·확인 대기를 돌려준다. 화면이 필요한 동작에는 실제 앱 호스트가 필요하다. |
| `VoiceInput` | 호스트의 정책에 따라 마이크 권한을 확인하고 오디오 세션과 녹음·취소 수명을 관리한다. 이미 앱이 관리하면 그 경로를 빌린다. | 발화 ID별 중간·확정 전사, 중단 또는 사용 불가 사유를 반환한다. 앱 명령 실행과 승인은 맡지 않는다. |
| `WebActions` | 허용된 웹 명령과 입력을 출처·프레임·문서 세대에 묶는다. 브라우저별 구현은 선택한다. | 관찰한 결과, 미지원, 문서 만료 또는 결과 불명을 반환한다. 계정과 앱 권한은 호스트에 남긴다. |
| 호스트 | 현재 창(scene), 문서 ID, 판본, 접근 권한을 확인한다. 명령을 실행하고 표시된 편집기 상태를 읽는다. | 요청별로 실제 대상과 편집 가능 여부를 확인한다. 다른 창이나 동명 문서로 대신 열지 않는다. |
| Runo 어댑터 | 이 어댑터만 SDK 도구 계약과 앱 명령을 함께 안다. 호출 인수를 검사하고 세션·호출 ID를 앱 요청에 연결한다. | 확인된 결과를 원래 호출의 `ToolResult`로 돌려준다. 실행 전 차단과 실행 후 결과 불명을 구분하고 승인·복구는 기존 루프에 맡긴다. |

세 이름은 제안하는 책임 단위다. 우선 기존 앱 안에서 각각 독립 호출할 수 있게 한다. 음성은 텍스트로, 웹은 허용된 명령으로 호스트에 전달한다. 세 기능 모두 Runo 없이 사용할 수 있고 서로를 필수로 가져오지 않는다. Runo를 연결하면 에이전트가 도구를 선택하고 Runo가 세션·승인 결정·효과 기록과 복구를 관리한다. 실제 실행 권한은 호스트가 확인한다.

**연결 방식의 선택**　버튼이나 정해진 단축 동작은 타입이 있는 Swift 함수를 직결한다. 자연어 요청까지 받으면 같은 함수에 `AgentTool`을 붙이고 여러 도구가 모일 때 `ToolPack`으로 묶는다. 이 경로를 비교 기준으로 삼되 특정 프레임워크를 의무화하지 않는다. 같은 요청과 실패 사례로 대상 선택 정확도, 관찰까지 걸린 시간, 중복 실행, 추가 의존성과 운영 비용을 비교한다. 승인·복구 조건을 유지하면서 측정한 이점이 전환 비용보다 클 때 교체한다. 별도 서버는 다른 프로세스나 원격 소비자가 필요할 때 검토한다.

**에이전트가 사용하는 인터페이스**

1. **탐색.** 호스트가 `discoverTools`와 `toolContract`로 도구와 입력 조건을 확인한다. 호스트의 현재 상태를 더해 실행 가능, 대상 선택 필요, 권한 없음과 그 이유를 에이전트에 알린다. [등록 정보](../Agent/RunoPackage/Sources/RunoExecution/Tools/ToolRegistry.swift)만으로 실행 권한을 판단하지 않는다.
2. **입력과 결정.** “이 문서를 열어 줘”에는 `editor.open`과 빈 인수 `{}`로 충분하도록 한다. 모델이 파일 경로·창·판본·권한을 지정하지 않는다. 호스트가 요청 시점의 선택을 고정할 수 없으면 먼저 선택을 요청한다. 승인이 필요하면 기존 승인 경로에서 기다리고 실행 직전에도 원래 대상을 대조한다.
3. **관찰과 다음 행동.** 접수 뒤 실제 편집 가능 상태를 기다린다. 결과에는 원 요청 ID, 상태, 허용된 대상 식별자, 관찰한 판본과 편집 가능 여부, 실패 이유와 다음 행동을 필요한 만큼만 담는다. 완료하면 종료하고, 선택이 바뀌면 재선택을 요청하고, 거절되면 멈춘다. 관찰이 끊기면 원 요청 조회만 허용한다.
4. **복귀.** 같은 저장소와 호스트 범위에서 `context.sessionID`와 `call.id`로 원 요청을 찾는다. 같은 키에 다른 대상이나 내용이 오면 거부한다. 효과 여부를 모르면 `EffectFailure.outcomeUnknown`으로 남기고 앱 기록과 원장을 확인한다. 뒤늦은 완료는 원 요청에만 반영한다. 지금 편집기가 보인다는 사실만으로 과거 요청의 성공을 추정하지 않는다.

**사람이 사용하는 화면**　기존 열기 버튼은 위 앱 명령을 직접 호출한다. 에이전트 요청에는 대상과 예상 효과를 설명하고 필요한 경우 수정·승인·거절·중단을 제공한다. 대상을 수정하면 기존 승인을 재사용하지 않는다. 중단 요청과 실제 중단, 완료와 확인 대기를 구분해 표시한다. 사람에게 편집기나 원 요청의 확인 결과로 돌아갈 경로를 제공한다.

### 웹에서 도구를 제공하고 사용하는 세 경로

**현재 범위**　[RunoWeb](../Agent/RunoPackage/Sources/RunoWeb/Web.swift)은 검색·가져오기, [RunoBrowser](../Agent/RunoPackage/Sources/RunoBrowser/BrowserToolPack.swift)는 브라우저 세션 조작, [RunoSkillsWeb](../Agent/RunoPackage/Sources/RunoSkillsWeb/Runner/WebKitSkillRunner.swift)은 스킬 스크립트 실행을 맡는다. 이 경로에서 WebMCP 도구 등록·발견 구현은 확인되지 않았다. 기존 기능은 유지하고 다음 연결만 선택적으로 추가한다.

| 경로 | 연결과 제한 |
| --- | --- |
| 소유한 웹 페이지 → 지원 브라우저 | 페이지가 기존 도메인 명령을 WebMCP 도구로 등록한다. 입력·결과 스키마와 준비 상태를 브라우저 판본별로 확인한다. 등록 직후 목록이 비었다면 준비 대기와 미지원을 구분한다. |
| 앱이 관리하는 WKWebView → 호스트 | [메시지와 응답](https://developer.apple.com/documentation/webkit/wkscriptmessagehandlerwithreply) 및 [프레임 정보](https://developer.apple.com/documentation/webkit/wkframeinfo)를 이용한다. 허용한 출처의 주 프레임과 현재 문서에 한해 구조화된 요청을 같은 앱 명령으로 전달한다. 페이지가 주장하는 출처를 신뢰하지 않는다. |
| 외부 웹 도구 → Runo | 실제 사용처가 생기면 지원 브라우저나 호스트가 공개한 도구만 별도 어댑터로 받아들인다. 도구 설명은 외부 데이터로 취급한다. 출처·문서·도구 정의·인수를 승인 대상에 묶고 실행 직전에 대조한다. 기존 세션의 도구 정의를 동적으로 교체하지 않는다. |

웹이 명령을 소유하면 웹 버튼·WebMCP 등록 도구·앱 내 웹 연결이 같은 JavaScript 업무 함수를 호출한다. 네이티브 앱이 소유하면 허용된 진입점 모두 같은 Swift 함수를 호출한다. 업무 로직과 권한 판정을 두 언어에 중복 구현하지 않는다.

문서 전환 시 이전 등록과 대기 중인 승인을 무효화한다. 실행 전이면 중단하고, 이미 시작했다면 원래 대상에서 결과를 확인할 때까지 미확정으로 둔다. 외부 사이트에 앱 브리지·기존 로그인 세션·자격 증명을 자동 제공하지 않는다. 지원하지 않는 동작은 이유를 반환하며 임의 JavaScript나 좌표 클릭으로 우회하지 않는다.

**2026년 12월 공개 자료**　[WebML 커뮤니티 그룹의 12월 18일 초안](https://webmachinelearning.github.io/webmcp/)은 확정 표준이 아니다. 등록은 `window.toolManager.registerTool`, 발견은 `document.modelContext.getTools`로 구분한다. [Chrome의 12월 14일 구현 기록](https://developer.chrome.com/docs/ai/webmcp/updates)은 `document.modelContext.registerTool`을 사용한다. `outputSchema`와 `waitForToolsUntil` 지원은 각각 확인한다. [Edge의 공개 시험](https://learn.microsoft.com/en-us/microsoft-edge/web-ai/webmcp)도 참여 조건을 확인한다. 브라우저 이름만으로 지원을 판단하지 않는다.

WKWebView 메시지 브리지와 [Safari 개발자용 MCP 서버](https://webkit.org/blog/18136/introducing-the-safari-mcp-server-for-web-developers/)는 각각 별도 경로다. Safari·WKWebView의 네이티브 WebMCP 지원은 미확인이다. 대상 OS·브라우저·앱 판본별로 발견·승인·실행·문서 전환을 관찰한 범위만 지원으로 표시한다. 외부 MCP 서버나 HTTP 전송이 필요할 때는 [공식 Swift SDK 1.0의 Tier 1 발표](https://blog.modelcontextprotocol.io/posts/swift-sdk-tier-1/)를 기준으로 재사용을 검토한다. 세 방식 사이의 자동 호환을 가정하지 않는다.

[WebKit의 공식 입장](https://github.com/WebKit/standards-positions/issues/670)은 WebMCP 제안에 반대(`position: oppose`)다. [WebMCP 구현 현황](https://github.com/webmachinelearning/webmcp/blob/main/implementation-status.md)에 따르면 폴리필로 페이지에서 도구를 등록하고 시험할 수 있지만, 브라우저 에이전트에 연결하려면 브라우저의 네이티브 지원이 필요하다.

### 소비 제품에서 채택할 순서와 조건

**현재 확인 범위**　[검증 앱](../Qualification/RunoConsumer/App/ConsumerHost.swift)은 [합성 문서](../Qualification/RunoConsumer/App/DocumentFixture.swift)의 `record.replace`를 등록하고 [제어된 모델](../Qualification/RunoConsumer/App/ControlledClient.swift)이 호출을 만든다. [스킬 파일 화면](../UI/Chat/Sources/RunoChatUI/AgentUISkillsView.swift)은 `canEdit`에 따라 [편집기](../UI/Chat/Sources/RunoChatUI/WorkspaceDocumentEditor.swift)를 구성한다. 검증 앱에서 실제 제품 문서의 열기 명령과 연결된 경로는 확인하지 못했다. 첫 앱과 둘째 앱은 미정이며 아래 수치는 인수 목표다. [기존 실행 근거](production/QUALIFICATION.md)를 제품 동작의 통과로 옮기지 않는다.

1. **텍스트로 편집기 열기.** 첫 앱에서 기존 버튼이 호출하는 함수와 편집기가 표시된 뒤 상태를 읽는 지점을 먼저 특정한다. 각 경로를 같은 초기 상태에서 따로 확인한다. 명령 반환값과 별도로 앱에서 실제 창·문서 ID·판본·편집 입력 활성 여부와 쓰기 횟수를 읽는다. 화면을 관찰할 수 없으면 성공을 보류한다.

   `editor.open`은 화면을 바꾸므로 원장 기반 복구를 제공할 때는 기존 `.mutation` 경로로 등록한다. 문서 쓰기 0건은 원장 기록을 제외한 수치다.
   호스트는 창·포커스 전환이 미저장 초안 편집을 방해할 경우 정책에 따라 전환을 보류하거나 사용자에게 확인한다.

   | 확인 경로 | 통과 조건 |
   | --- | --- |
   | 사람의 버튼과 고정된 도구 호출 | 버튼은 Runo 없이, 도구는 고정 호출을 어댑터로 전달해 같은 열기 함수를 호출한다. 각각 지정한 창에 해당 문서의 편집기 1개, 중복 0개, 문서 쓰기 0건이다. |
   | 실제 에이전트의 자율 선택 | 자연어만 주고 도구명·호출을 강제하지 않는다. 모델이 스스로 선택한 도구와 인수, 승인 분기, 앱 관찰 결과를 연결한다. 앞 행과 같은 결과를 확인해야 한다. 고정 호출만 성공하면 이 항목은 미확인이다. |
   | 재전송·거절·오래된 요청 | 같은 세션에서 같은 호출 ID를 재전송하면 원 영수증만 조회한다. 재전송, 승인 거절, 권한 철회, 실행 전 창·문서·판본 변경 시 새 편집기 0개, 문서 쓰기 0건이다. 늦은 응답이 새 선택을 덮어쓰지 않는다. |
   | 새 호출 ID로 이미 열린 문서 요청 | 과거 성공 영수증을 재사용하지 않는다. 현재 창에서 문서 ID·판본·편집 가능 상태를 다시 확인해 일치하면 기존 편집기 1개를 유지한다. 새 화면 0개, 문서 쓰기 0건이다. |
   | 실행 후 응답 유실 | 실제 반영 여부를 확정할 때까지 다시 열지 않는다. 복귀 후 추가 실행 0회이며 증거가 없으면 결과 불명을 유지한다. |

2. **웹에서 같은 명령 대조.** 소유한 WKWebView의 앱 브리지와 지원 Chrome의 WebMCP를 각각 확인한다. 각 호스트가 실제로 제공하는 같은 문서 열기를 사용한다. 웹 편집기와 네이티브 편집기의 결과를 구분하고 각각 지정 대상의 편집기 1개, 오작동·중복·문서 쓰기 0건을 확인한다. 외부 프레임, 승인 중 탐색, 실행 전 중단은 실행 0회다. 시작 후 탐색이나 중단은 이전 결과가 새 화면에 반영된 횟수와 자동 재실행이 모두 0회여야 한다.
3. **음성으로 같은 요청 전달.** 중간 전사는 표시와 읽기 준비에만 쓴다. 확정된 발화만 ID당 한 번 텍스트로 전달한다. 녹음 종료·전사 전송·효과 승인을 분리한다. 마이크 중단, 경로 변경, 취소 후 늦은 전사, 종료 중복으로 명령이 추가되지 않아야 한다. 잠금 화면에는 전사와 문서명을 표시하지 않는다.
4. **초안 검토 후 저장.** 열기와 저장을 별도 동작으로 두고 변경 내용을 보여 준 뒤 명시적으로 승인받는다. 앱은 저장 직전에 대상·판본·쓰기 권한을 다시 대조한다. 저장 후 문서를 다시 열어 승인된 내용과 새 판본이 일치하는지 확인한다. 응답을 잃으면 원래 세션·호출 ID와 요청 내용으로 앱의 저장 결과와 Runo 영수증을 대조한다. `toolEffect`와 `inspectRecovery`로 조회하고 확인한 결과만 `resolveToolEffect`로 조정한다. 결과가 불명확하면 새 ID로도 자동 재실행하지 않는다.
5. **둘째 앱에서 반복 확인.** 같은 입력·승인·복구 조건을 둘째 앱의 기존 명령으로 충족한 뒤 입력·결과·실패 의미가 같고 Runo 없이 직접 쓸 수 있는 공통 기능만 독립 패키지로 분리한다. 제품별 화면·권한·저장은 각 앱에 둔다. 시스템 진입점이 필요할 때만 App Intents에서 같은 도메인 명령을 호출한다.

외부 소비자가 실제로 필요할 때만 같은 명령과 결과를 CLI 또는 MCP 어댑터로 노출한다. 첫 단계에서는 별도 레지스트리·사양 생성기·실행 루프를 추가하지 않는다. 임의 명령을 받는 범용 도구, 화면 좌표 조작과 다른 앱 제어는 제외한다.

### 음성 구현과 외부 소스 선택

- [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer)를 로컬 인식 후보로 둔다. OS·언어·설치 상태와 실제 사용 가능 여부를 확인한다. 사용할 수 없으면 이유와 키보드 입력을 제공한다. 계정 연결과 외부 전송에는 명시적 동의가 필요하며 공급자를 자동 전환하지 않는다. 음성 출력(TTS)은 읽어 주기 수요가 생길 때 별도 UI 모듈로 선택한다.
- [OpenSky의 12월 22일 중단 버튼 회귀 사례](https://github.com/saadkamal/opensky/pull/613)를 인수 조건에 반영한다. 녹음이 끝난 뒤 모델 응답이나 승인을 기다리는 동안에도 중단 버튼과 현재 단계를 표시한다. 사람이 개입하면 새 실행을 멈추고 이미 시작한 효과의 확인 상태를 보여 준다.

- [Stardive beta 2 고정 원본](https://github.com/DanielOu1208/stardive/commit/9b6167355567ea8e61b223c3ab4e98c788dea256)의 `Protocol`과 `SonioxSpeech`를 참고해 전사 이벤트·음성 상태·마이크 중단과 오디오 경로 변경 사례를 비교한다. 기존 캡처기로 충족하지 못하는 부분만 파일과 관련 테스트 단위로 검토하고 출처·라이선스·고지를 보존한다. Soniox는 외부 전송이 필요한 제품 요구와 별도 승인이 있을 때만 선택한다. AgentLoop·RunnerClient·ActionModels는 이식하지 않는다.
- [DeepSeek Harness 고정 설계](https://github.com/deepseek-ai/deepseek-harness/blob/d825db70e0ca26a3752ca6ddb4f86909d950ee6c/docs/architecture.md)에서는 계약·구현·소비자를 분리하는 원칙만 참고한다. 다른 앱이나 시스템의 제어, 런타임 플러그인 로더, 별도 실행 서버와 공용 DB는 이 범위에서 제외한다.
