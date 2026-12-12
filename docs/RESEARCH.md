# 외부 근거·버전 기준

## 최신 모델·SDK·설정 · 2026-12-04

[현재 의존성 표](PACKAGING.md#current-dependencies--2026-12-04)는 공식 최신 배포본과 manifest·lockfile을 대조했다. 모델 파일은 [LFM3 QAD GGUF](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF), [공식 MLX](https://huggingface.co/LiquidAI/LFM3-1.7B-MLX-4bit), [모바일 LiteRT](https://huggingface.co/litert-community/LFM3-1.7B-LiteRT)의 현재 metadata를 조회하고 기존 immutable revision·파일·크기·SHA를 유지했다. 최신 게시글 날짜만으로 검증된 weight를 교체하지 않는다.

- MLX의 공식 LFM3 4/8비트 주소 설치는 [일반 대화 권장값](https://huggingface.co/LiquidAI/LFM3-1.7B) temperature 0.1, topK 50, repetition penalty 1.1을 사용한다. topP는 1로 추가 절단하지 않는다. 저장된 명시적 설정과 다른 모델 기본값은 유지한다.
- LEAP의 최신 공개 버전은 0.11.0-4-SNAPSHOT이지만 [upstream 지원 종료](https://docs.liquid.ai/deployment/on-device/llama-cpp/migrating-from-leap-sdk) 상태다. 정확한 QAD의 iPhone 15 native 실행은 현재 검증 보고서에서 확인했다. SDK 내부 미지정 sampling 처리와 전체 기기/수명 조합은 미확인이다.
- ChatGPT service profile의 clientVersion·sourceRevision은 당시 배포된 [Codex rust-v0.174.0](https://github.com/openai/codex/releases/tag/rust-v0.174.0), commit `2d42293d1d32079068f1e4ed8aa70fdbf146ec01`로 갱신했다. 같은 revision의 [client ID](https://github.com/openai/codex/blob/2d42293d1d32079068f1e4ed8aa70fdbf146ec01/codex-rs/login/src/auth/manager.rs#L1897), [originator](https://github.com/openai/codex/blob/2d42293d1d32079068f1e4ed8aa70fdbf146ec01/codex-rs/login/src/auth/default_client.rs#L42), [issuer·callback port](https://github.com/openai/codex/blob/2d42293d1d32079068f1e4ed8aa70fdbf146ec01/codex-rs/login/src/server.rs#L78)를 대조했다. 기존 OAuth·endpoint·Keychain namespace·credential schema는 유지한다. commit 대조는 최신 실계정 서비스 호환성의 증거가 아니다.
- 별도 voice API의 LFM2.5 Audio와 EmbeddingGemma 2 artifact는 현재도 사용하는 제품 입력이다. repository metadata와 고정 파일이 일치하여 보존했다. 이름만 LFM3로 바꾸거나 음성 기능을 삭제하지 않는다.
- 메모리 추천 상한·다운로드 예산·callback deadline·저장 식별자는 내부 정책·계약이다. 외부 최신 버전과 혼동하여 임의 변경하지 않는다.

모델 선정에 사용한 공개 자료와 [실행 범위](production/QUALIFICATION.md)와 과거 기록을 구분한다.

## 과거 조사


> 아래는 입력 baseline의 기록이다. 현재 구현/숫자/출시 판정은 [Production review](production/IMPLEMENTATION_REVIEW.md)와 [Qualification](production/QUALIFICATION.md)을 따른다.

## 이번 확인

확인일 2026-09-20. 로컬 compiler는 Swift 6.2.1, Linux x86_64다. 외부 자료는 언어 의미의 근거이며 이 저장소의 build/runtime 성공 증거가 아니다.

| 출처·버전 | 확인한 의미 | 적용·한계 |
|---|---|---|
| [Swift 공식 언어 문서 — Concurrency](https://github.com/swiftlang/swift-book/blob/main/TSPL.docc/LanguageGuide/Concurrency.md), main 조회본 | cancellation은 협력적이며 Task.checkCancellation/isCancelled로 관찰한다. unstructured task의 수명 책임은 생성자에게 있다 | registry/Hub 취소 경계와 producer completion 구분. native SDK가 종료됐다는 증거는 별도 |

현재 웹 문서의 main은 변경 가능한 참조다. 현재 상태는 [출시 판단](production/QUALIFICATION.md)에서 다룬다. 외부 Swift 문서는 설계 근거로만 사용한다.

## 입력에서 보존한 참고

[동결된 조사 입력](design-input/docs/research/2026-09-20-foundation-models-compat.md)의 Apple LanguageModel, foundation-models-utilities와 고정 MLXFoundationModels revision은 기존 설계 배경이다. 이번 검토에서 최신 Apple API signature·SDK27 설치·native inference를 검증했다고 승계하지 않는다.

실제 availability/conditional import/정확한 API 사용은 각 manifest/source가 정의한다. 실행 시점 OS 조건과 compiler가 선언을 볼 수 있는 SDK 조건은 다르다. 이 환경에서 제외되는 native 본문은 NOT_RUN이다.

## Dependency 판단

외부 pin/lockfile은 변경하지 않았다. MLX·LEAP·LiteRT의 선언/의존 방향은 source 검사 범위이며 remote resolve·binary link·실기기 동작은 별도다. ASKAgentTools의 이번 실행 실패는 Git cache/repository 경로 진단으로 기록했다. 과거 DNS 실패를 현재 원인으로 확정하거나 dependency/stub으로 우회하지 않았다.

source revision, Swift tools version, binary version, OS deployment target, model artifact digest는 서로 다른 식별자다.

## 2026-09-20 — ChatGPT owned completion 후속

실제 local URLSession 실패 로그와 Swift 6.2.1 FoundationNetworking의 redirect callback 구현을 대조했다. callback 전에 session cancellation을 진행하면 내부 redirect 대기 상태와 충돌할 수 있으므로 거절 callback을 완료한 뒤 task 종료 경계에서 정리한다.

Apple의 `didBecomeInvalidWithError` 계약은 `finishTasksAndInvalidate`가 마지막 task 종료를 기다리는 반면 `invalidateAndCancel`은 invalidation callback을 즉시 전달할 수 있다고 설명한다. 이에 task completion과 session invalidation 둘 다를 completion receipt로 요구했다. 실제 코드/시험이 현재 동작의 근거이며 아래 문서는 설계 계약의 근거다.

- [Apple: session invalidation callback](https://developer.apple.com/documentation/foundation/urlsessiondelegate/urlsession(_:didbecomeinvalidwitherror:))
- [Apple: invalidateAndCancel](https://developer.apple.com/documentation/foundation/urlsession/invalidateandcancel())
- [Swift 6.2.1 FoundationNetworking redirect implementation](https://github.com/swiftlang/swift-corelibs-foundation/blob/swift-6.2.1-RELEASE/Sources/FoundationNetworking/URLSession/HTTP/HTTPURLProtocol.swift)

당시 Codex protocol 참조는 [rust-v0.161.0](https://github.com/openai/codex/releases/tag/rust-v0.161.0)의 `979011409de0a60b52f179721948e65531d26144`로 갱신했다. 공식 login/auth/default client의 issuer·client ID·originator·callback port와 모델 backend 주소를 대조했다. commit의 존재가 실계정 text/image endpoint 호환성을 증명하지는 않는다.

## Apple Agent 도구 인계 · 2026-12-02

공식 구현과 원 논문을 직접 확인하고 기존 owner 안에서 다음 범위만 반영했다. upstream 코드를 복사하거나 의존성을 추가하지 않았다.

- [OpenMinis SkillStore](https://github.com/OpenMinis/OpenMinis/blob/f74bca69aaf028209a80435e8c805cb5db21bfa9/src/ios/Agent/Session/SkillStore.swift): metadata catalog와 필요 시 SKILL.md 읽기를 분리한다. Runo의 기존 immutable selected Skill snapshot/catalog→load_skill 경로를 재사용하고 실제 Apple 요청으로 검증한다.
- [OpenClaw skill prompt](https://github.com/openclaw/openclaw/blob/219b6b0f80250dca9b3d5bec9456243caad691a9/src/agents/system-prompt-skills.ts): 읽기/검색 도구의 실제 가용성에 맞춰 catalog를 구성하고 선택한 지침만 로딩한다. Runo는 현재 검색 도구가 없으므로 기존 이름·설명 catalog를 보존한다. 새 검색 계층·자동화를 추가하지 않는다.
- [ReAct 원 논문](https://arxiv.org/html/2210.03629v3): 외부 관찰을 다음 행동에 연결하는 반복을 참고했다. 기존 Agent loop에 native tool suggestion→승인/실행→같은 ID의 관찰 결과→다음 모델 요청을 연결한다. 별도 reasoning trace 엔진은 만들지 않는다.
- [AgentDojo 원 논문](https://arxiv.org/html/2406.13352v3): 외부 도구 데이터에 포함된 지시의 위험을 근거로 memo 결과를 native toolOutput에 유지한다. 선택한 로컬 SKILL 지침과 메모 관찰을 구분하는 프롬프트 규칙을 명시하고, 승인 권한은 Agent의 기존 validator/approval/effect ledger가 집행한다. 이는 전체 prompt injection 방어 또는 AgentDojo 점수 인증이 아니다.
- [Apple 도구 호출](https://developer.apple.com/documentation/foundationmodels/expanding-generation-with-tool-calling), [WWDC26 profile·transcript 설명](https://developer.apple.com/videos/play/wwdc2026/242/): onToolCall의 error 인계와 preserveTranscript, native transcript 원래 ID 재생을 사용한다. 설치된 FoundationModels 2.1.14 / SDK 27.2 선언과 대조했다.
- [SDK 27 오류 전환](https://developer.apple.com/documentation/foundationmodels/languagemodelsession/generationerror), [지원하지 않는 guide](https://developer.apple.com/documentation/foundationmodels/languagemodelerror/unsupportedgenerationguide(_:)): 실제 unsupported regex 오류로 새 LanguageModelError 매핑 누락을 확인하고 기존 공통 오류 코드에 연결했다. native 문자열 길이 guide는 사용하지 않으며 실행 전 길이 검증은 Agent에 남긴다.

관찰한 모델의 실행 예고문·식별자 누락·deadline은 실패로 보존한다. required/disabled는 host의 명시 generation 정책이며 승인·실행이나 자동 실패 복구를 대신하지 않는다. 현재 [실행 범위](production/QUALIFICATION.md)를 참고한다.

## 최소 모바일 에이전트 비교 · 2026-12-02

Runo를 Swift 앱에 내장하는 기준 구현으로 선택한다. 앱과 OS가 승인 UI와 기기 권한을 맡고, SDK가 모델 실행·도구 결과·승인·복구를 한 세션에서 처리한다. 목표가 다른 앱의 Android 화면을 조작하는 전용 앱으로 바뀌면 Mika의 기기 실행 경로로 선택을 다시 평가한다. 터미널 안의 코딩이 목표라면 Pi의 기본 도구와 세션 규칙이 평가 기준이다.

### 같은 점검 시나리오로 비교

비교 입력은 기록을 읽고 초안을 작성하는 요청이다. 다음 순서로 소스를 추적했다. 요청 진입 → 지침·도구 노출 → 권한 판단 → 실행 → 결과 저장 → 중지·재개. 외부 후보는 아래 Git 커밋의 도달 가능한 소스에서 확인했다. 외부 앱의 실제 단말 동작과 모델 품질은 [UNVERIFIED]이다.

| 프로젝트와 입력 | 코드에서 확인한 상태·권한 경계 | Runo에 적용할 판단 |
| --- | --- | --- |
| **Mika** · Android 앱의 `TaskLaunchOps.begin`에서 작업을 열고 `AgentLoop`가 실행한다. | 위험과 실행 출처로 허용·질문·거절을 결정한다. 화면 확인은 승인한 대상·내용과 실제 단계가 일치할 때 1회 사용한다. 사용자 중지는 `RunInbox` 또는 현재 작업에 전달한다. 재시작 시 미완료 실행을 중단 상태로 표시하고 결과 전달 상태를 별도로 조정한다. [작업 진입](https://github.com/wangzan101/Mika/blob/d998e0f80a7384f23b32db9fc51de10285125843/app/src/main/java/com/wangzan101/mika/task/TaskLaunchOps.kt#L63) · [위험 판단](https://github.com/wangzan101/Mika/blob/d998e0f80a7384f23b32db9fc51de10285125843/core/src/main/kotlin/com/wangzan101/mika/core/action/Approval.kt#L42-L62) · [중단 복구](https://github.com/wangzan101/Mika/blob/d998e0f80a7384f23b32db9fc51de10285125843/app/src/main/java/com/wangzan101/mika/task/RunRecovery.kt#L55-L85) | 승인 화면에 정확한 대상과 변경 내용을 표시한다. 승인 ID와 도구 인수 검증에는 기존 Agent 원장을 사용한다. |
| **김치닷** · Android 활동이 `CommandSession`과 `Agent.run`을 연다. | 일반 모드는 요청별 도구 스키마를 좁힌다. 도구 확장 요청 뒤 전체 목록을 열 수 있다. 동일 도구·인수·결과의 반복을 감지해 모델에 경고하며, 시간 예산을 별도로 집행한다. 살펴본 경로에서 `Store`는 대화·메모리·할 일을 저장한다. [요청과 도구 선택](https://github.com/johunsang/kimchidot/blob/cf285b8e10481639ada910d713d75038372cb802/app/src/main/java/com/kekestudio/kimchi/Agent.kt#L297-L350) · [도구 호출과 정지](https://github.com/johunsang/kimchidot/blob/cf285b8e10481639ada910d713d75038372cb802/app/src/main/java/com/kekestudio/kimchi/Agent.kt#L416-L493) · [저장](https://github.com/johunsang/kimchidot/blob/cf285b8e10481639ada910d713d75038372cb802/app/src/main/java/com/kekestudio/kimchi/Store.kt#L16-L48) | 초기 도구 목록을 좁히는 효과를 채택한다. 앱이 등록한 범위를 권한 상한으로 두고, 기존 반복 차단과 모델 시간 제한을 사용한다. |
| **OpenMinis** · iOS 앱의 `runAgentLoop`와 `SkillStore`를 추적했다. | 세션이 허용한 스킬의 메타데이터를 프롬프트에 넣고 필요할 때 `SKILL.md`를 읽는다. 사람에게 묻는 요청은 카드를 띄우기 전에 저장한다. 지연 응답 모드는 결과를 다음 입력으로 전달하며, 일반 모드의 복원은 기존 도구 ID로 결과를 찾는다. [iOS 실행 진입](https://github.com/OpenMinis/OpenMinis/blob/1a71df0f381cefde80bf912b723de6f9831bc177/src/ios/Agent/Chat/AIChatViewModel%2BAgentLoop.swift#L90-L106) · [스킬 노출](https://github.com/OpenMinis/OpenMinis/blob/1a71df0f381cefde80bf912b723de6f9831bc177/src/ios/Agent/Session/SkillStore.swift#L1314-L1342) · [저장과 응답](https://github.com/OpenMinis/OpenMinis/blob/1a71df0f381cefde80bf912b723de6f9831bc177/src/ios/Agent/Chat/AIChatViewModel%2BUserAsk.swift#L106-L144) | 저장한 요청을 기준으로 UI를 표시한다. Runo의 승인 대기는 해당 도구 묶음을 멈추고 명시적 승인을 받아 재개한다. |
| **Pi** · `agentLoop`에 모델·도구·종료 신호를 넘기는 코딩 도구다. | 도구 요청을 검증하고 이전·이후 훅을 호출한다. `SessionManager`가 대화 트리를 JSONL에 저장한다. 기본 코딩 도구 구성은 읽기·실행·수정·쓰기로 작다. [루프와 훅](https://github.com/earendil-works/pi/blob/cdb4803db021bb75fc143129985b9b0663e80d67/packages/agent/src/agent-loop.ts#L706-L766) · [대화 저장](https://github.com/earendil-works/pi/blob/cdb4803db021bb75fc143129985b9b0663e80d67/packages/coding-agent/src/core/session-manager.ts#L989-L999) · [기본 도구](https://github.com/earendil-works/pi/blob/cdb4803db021bb75fc143129985b9b0663e80d67/packages/coding-agent/src/core/tools/index.ts#L195-L204) | 기본 모델·도구 조립을 좁게 유지한다. 승인과 외부 효과를 다루는 앱은 Runo의 영속 기록을 사용한다. |
| **Runo** · `Agent.run`, 이름 있는 에이전트는 `AgentManager.run`이다. | 모델이 요청한 도구는 스키마 검증과 승인 뒤에 실행된다. `ModelRuntime`이 취소와 종료를 관리한다. 저장된 결과는 호출 ID로 재사용하며, 결과를 알 수 없는 외부 효과는 확인이나 명시적 조정이 필요하다. [호출 진입](../Agent/RunoPackage/Sources/Runo/Public/Agent.swift) · [승인과 효과](../Agent/RunoPackage/Sources/RunoExecution/AgentLoop/AgentLoopToolProcessor.swift) | 최소 구성에 Apple 시스템 모델, 선택 Soul·Skill, 앱이 등록한 Swift 도구, 영속 승인·복구만 넣는다. |

### 적용한 변경과 범위

- **승인 대기에서 실행 반환.** 이전 점검 준비 단계는 저장된 승인을 반복 조회하고 작업을 취소한 뒤 대기를 다시 읽었다. Sumday 작업 트리의 `JournalConversationAdapter.runAgent`도 기존 SDK pin에서 이 대기를 받기 위해 자식 작업을 취소한다.
- `AgentApproval.deferToHost`로 `run`이 영속 `.waiting`을 반환한다. 도구가 여럿이면 첫 승인 대기에서 멈춘다. 다시 연 세션에서도 같은 승인 ID를 읽고 `resolveApproval`로 처리한다. 인라인 승인과 사후 결정은 같은 승인 커밋 경로를 사용한다. [실행 계약](../Agent/RunoPackage/docs/AGENT_MANAGEMENT.md#실행검토복구) · [실제 점검 진입점](../Qualification/ResponsePolicies/Sources/InspectionDraftQualification/InspectionDraftQualification.swift)
- **도구와 스킬 노출.** 앱에 필요한 도구와 선택 스킬만 조립한다. 이름·설명을 먼저 제공하고 본문은 `load_skill`로 읽는다. 큰 카탈로그에서 실제 요청 크기나 도구 선택 실패를 측정한 경우에만 예산과 탐색을 재검토한다. [Agent Skills 사양](https://agentskills.io/specification) · [Mika 스킬 인덱스](https://github.com/wangzan101/Mika/blob/d998e0f80a7384f23b32db9fc51de10285125843/core/src/main/kotlin/com/wangzan101/mika/core/agent/GuideRecommender.kt#L25-L74)
- **기본 구성 범위.** `Agent`와 Apple provider를 선택한다. 이름 있는 Soul·Skill을 관리할 때는 `AgentManager`를 사용한다. 별도 목표 엔진, 다중 에이전트, 브라우저·셸, 지식 색인과 공급자별 SDK는 최소 구성에 추가할 근거가 없다. 배포용 루트의 패키지 요구사항과 네이티브 최소 구성은 [패키징](PACKAGING.md#source-package-closures)에서 확인한다.

ReAct의 도구 실행·관찰 반복은 기존 루프의 근거다. AgentDojo를 참고해 외부 도구 결과를 지침이나 승인 입력으로 사용하지 않는 경계를 유지한다. 판단 범위가 작을 때는 단일 실행 흐름과 제한된 도구부터 시작한다. [ReAct](https://arxiv.org/abs/2210.03629) · [AgentDojo](https://arxiv.org/abs/2406.13352) · [Anthropic의 에이전트 설계](https://www.anthropic.com/research/building-effective-agents)

Mac 실모델, 커널과 Apple 전용 소스 구성은 [출시 판단](production/QUALIFICATION.md)에서 구분한다.
