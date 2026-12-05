# Apple 모델 adapter 경계 — ANALYSIS

## Verdict·책임 경계

**방향 MAINTAIN. AppleSystemModelProvider의 OS 27 도구 인계를 추가했다. 실제 실행 범위와 한계는 [검증 보고서](../../docs/verification/current/apple-tools-20261202/REPORT.md)를 따른다. FoundationModelsBridge 자체는 별도 text-only 경계다.** 서로 다른 두 Apple-facing adapter를 같은 vendor 경계 분석에 포함하지만 같은 구현이라고 합치지 않는다. `AppleSystemModelProvider`는 기존 provider connector이고 `FoundationModelsBridge`는 SDK 27 model→공통 LanguageModel projection이다. NativeLanguageModels façade와도 별개다.

## 공개 surface·입출력·호출·활성 조건

| Surface·활성 조건 | Caller→Handler | Input·검증 | State/Effect owner | Output·Failure | 근거 |
|---|---|---|---|---|---|
| 기존 Apple provider 등록 | host → FoundationModelsProviderConnector | OS/framework availability, model descriptor | connector / native client | availability, runtime | [FoundationModelsProviderConnector.swift](../../Providers/AppleSystemModel/Sources/AppleSystemModelProvider/FoundationModelsProviderConnector.swift) |
| 기존 owned generation | Runtime → FoundationModelsClient | 공통 request와 native adapter 계약 | native invocation operation | events/cancel/completion | [FoundationModelsClient.swift](../../Providers/AppleSystemModel/Sources/AppleSystemModelProvider/FoundationModelsClient.swift) |
| SDK 27 projection | host → FoundationLanguageModel executor | canImport module version + OS availability; text-only | 호출별 native LanguageModelSession | text response / mapped native failure | [FoundationLanguageModel.swift](Sources/FoundationModelsBridge/FoundationLanguageModel.swift) |

## 실제 흐름

`host가 Apple model 선택 → bridge descriptor → ModelRuntime → executor → leading instructions/history + final user 투영 → native session respond await → common response`. bridge는 독립 Task를 만들지 않는다. 중간 system role을 임의 재배열하거나 maxOutputBytes를 추정 token 수로 환산하지 않는다. tools/media/structured를 지원한다고 광고하지 않는다.

## 현재 state·contract·I/O owner

native framework가 실제 inference를 소유하고 공통 Runtime은 admission/drain 계약을 소유한다. native error의 category/type/underlyingError를 보존하는 adapter만 둔다. system-model availability는 host OS/model 조건이며 패키지가 보장하는 고정 상수가 아니다.

## 기능 현황

| 기능 | 연결 상태 | 계약 충족 상태 | 검증·적용 범위 | 근거 |
|---|---|---|---|---|
| 기존 provider common adapter 계약 | PUBLIC_LIBRARY | SATISFIED | 현재 provider 회귀·native 결과는 [2026-12-02 증거](../../docs/verification/current/apple-tools-20261202/REPORT.md); bridge 결과와 분리 | [FoundationModelsClient.swift](../../Providers/AppleSystemModel/Sources/AppleSystemModelProvider/FoundationModelsClient.swift) |
| SDK 27 text bridge | PUBLIC_LIBRARY | UNKNOWN | NOT_RUN — native SDK signature/link/response | [FoundationLanguageModel.swift](Sources/FoundationModelsBridge/FoundationLanguageModel.swift) |
| structured/macros/audio parity | ABSENT_IN_SCOPE | NOT_IMPLEMENTED | N/A — 현재 text bridge 비목표 | [API.md](../../docs/API.md) |

## 실패·취소·복구 / findings

**F09 / 미검증.** source에 조건부 compilation과 availability가 있다고 설치 SDK에서 API가 맞는 것은 아니다. native symbols가 Linux compilation에서 제외되는 성공은 qualification으로 세지 않는다.

**CONFLICT 방지:** 이 단방향 text bridge를 AcoSession 전체 대체로 기록하면 보존된 structured/audio/profile 계약이 사라진다. 이전 보관 API는 사용자의 명시적 폐기 요청으로 제거했으며 이 bridge의 기능 동등성을 뜻하지 않는다. 이번 검토는 OS/API version을 새로 확정하지 않았다.

## Gap·검증·근거

27 native compile/link, 실제 iPhone/macOS availability/취소/stream 응답을 확인해야 한다. 외부 docs URL은 참고이며 installed SDK가 우선한다. 출처·날짜는 [RESEARCH.md](../../docs/RESEARCH.md)에 별도로 기록한다.

## Apple Agent 도구 인계 · 2026-12-02

OS 27의 AppleSystemModelProvider는 모델이 생성한 도구 ID·이름·인자를 Agent로 반환하고 요청별 native session을 종료한다. 실제 실행·승인·결과·영속화·복구는 기존 Agent owner에 남는다. 다음 요청은 Agent의 assistant/tool 기록을 원래 ID의 native toolCalls/toolOutput으로 재구성한다. 도구 결과는 지시문으로 승격하지 않는다. OS 26은 기존 text-only 계약을 유지한다.

성공 조건은 SOUL 및 선택 SKILL의 필요 시 로딩, 실제 Swift 메모 조회, 같은 ID의 결과 재입력과 메모 식별자가 있는 초안이다. 승인 전 실행 0회, 승인 뒤 1회, 재개 시 중복 방지는 기존 상태·저널 경로로 검사한다. 취소·EOF 뒤 native isResponding 정착을 join하기 전 완료/재사용하지 않는다. 구조화 출력·미디어·지원하지 않는 schema는 명시적으로 거절한다. Mac 실제 추론과 iOS compile은 별도 증거다. Aco 의존성과 새 Agent 엔진은 추가하지 않는다.

문자열 길이는 원래 ToolSchema와 Agent ToolCallValidator가 검증한다. native parameter schema는 객체 구조·열거값·숫자/배열 범위를 안내하고 문자열 길이를 설명에 보존한다. Apple 모델에서 지원하지 않거나 과도한 bounded regex를 만들지 않으며, native schema만으로 전체 JSON Schema 검증을 보장하지 않는다.

`FoundationModelsProviderConnector`와 `AppleSystemModelProvider.makeRuntime`은 선택형 `toolCallingMode` 함수를 받는다. 기본은 automatic이며 OS 26 텍스트 호출 의미는 유지한다. host 함수는 frozen ModelRequest마다 started 전에 한 번 평가된다. required는 도구 제안을 필수로 만들 뿐 실행 승인이 아니며, disabled는 결과를 받은 뒤 텍스트 생성에 사용할 수 있다. 점검 consumer는 Agent 기록에 메모 결과가 없으면 required, 있으면 disabled를 선택한다. 이 함수는 상태·승인·저널을 소유하지 않는다.
