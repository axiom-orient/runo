# ChatGPTText

ChatGPT 계정 기반 Text service SDK입니다. `ChatGPTTextSession`이 catalog/model selection/quota를, `ChatGPTModelClient`가 ModelCore request·SSE·tool proposal·structured output을 소유합니다. Image와 Agent kernel에는 의존하지 않습니다.

사용자 메시지의 PNG/JPEG/WebP 이미지 입력은 Responses `input_image` data URL로 순서를 보존해 전달합니다. 이미지 한 장은 8 MiB, 요청 하나는 최대 16장과 합계 64 MiB로 제한합니다. 파일의 기본 구조와 선언한 형식이 맞는지 전송 전에 확인하고, 음성이나 다른 역할의 이미지 입력은 거절합니다. 이것은 사진 이해 입력이며 이미지 생성 effect가 아닙니다. 계정·선택 모델의 실제 서비스 허용과 시각적 이해 품질은 별도 실행 확인이 필요합니다.

```swift
import ChatGPTAccount
import LanguageModelCore
import ChatGPTText

// account는 host가 로그인한 공통 ChatGPTAccountSession입니다.
let text = ChatGPTTextSession(account: account)
let models = try await text.models()
let limits = try await text.rateLimits()
let client = try ChatGPTModelClient(text: text)
// request는 호출자가 만든 유효한 ModelRequest입니다.
let turn = try await client.generate(request: request)
```

`ChatGPTModelClient(account:...)` convenience도 제공합니다. metadata를 재사용할 때는 같은 TextSession을 공유합니다. account epoch가 달라진 cache는 사용하지 않습니다. exact model이 catalog에 없으면 모델을 바꾸지 않고 실패합니다.

직접 만든 `ChatGPTModelClient`는 처음 인증한 로그인에 연결됩니다. 복사한 클라이언트도 같은 로그인만 사용합니다. 로그아웃 후 다시 연결했다면 새 클라이언트를 만드세요. [실행기](../TextProvider/README.md)를 사용하는 앱은 실행기를 만들 때부터 로그인이 고정됩니다.

요청의 모델 ID, 모델 설명의 ID, 카탈로그에서 선택한 ID가 일치해야 합니다. 응답에 모델이나 요청 식별자가 있으면 한 스트림 안에서 같은 값인지 확인합니다. 응답이 중단되거나 거절된 경우 도구 호출을 실행 후보로 내보내지 않습니다. 연결이 끝나기 전에 받은 텍스트 조각은 잠정 결과입니다. 전송 종료와 계정 유효성까지 확인한 뒤 최종 답변을 전달합니다.

`stream`은 validated ModelRequest → started → delta/tool events → completed → EOF 또는 오류입니다. ToolCall은 실행 제안이며 직접 tool I/O를 수행하지 않습니다. Agent 사용은 [Text adapter](../TextProvider/README.md)를 통합니다. 명시 취소·HTTP 오류·잘린 SSE·응답 한도를 성공으로 숨기지 않습니다. 재인증 retry는 기존 bounded policy를 따르며 Image/다른 provider로 fallback하지 않습니다.

[manifest](Package.swift) · [Agent Current](../../../Agent/RunoPackage/docs/IMPLEMENTATION_STATUS.md) · [ModelCore 계약](../../../Model/LanguageModelCore/Sources/LanguageModelCore) · [출시 판단](../../../docs/production/QUALIFICATION.md). 전체 Apple client/실계정 E2E는 NOT_RUN입니다.

## 완료를 소유하는 스트림 소비

`generate`는 owned completion까지 기다린다. `stream`은 기존 event projection이다. 조기 종료·명시적 취소·재사용 경계를 관리할 때는 다음 API를 사용한다.

```swift
func consume(
  client: ChatGPTModelClient, request: ModelRequest,
  receive: @Sendable (ModelEvent) -> Void
) async throws {
  let invocation = client.invocation(request: request, onStarted: {})
  try await withTaskCancellationHandler {
    let reading: Result<Void, any Error>
    do {
      for try await event in invocation.events { receive(event) }
      reading = .success(())
    } catch {
      invocation.cancel()
      reading = .failure(error)
    }
    // 실패한 receipt를 다시 기다려 성공으로 바꾸지 않는다.
    try await invocation.waitForCompletion()
    try Task.checkCancellation()
    try reading.get()
  } onCancel: {
    invocation.cancel()
  }
}
```

`completed` event나 EOF만으로 native/remote 종료를 추론하지 않는다. cancel은 idempotent signal이고 wait는 이미 취소된 caller도 기다릴 수 있다. drain 실패를 무시하고 runtime을 재사용하지 않는다. custom transport는 Account README의 invocation 계약을 구현해야 한다.

## Qualification 상태

계정·catalog 준비 단계의 transport 종료 실패도 producer task의 실패로 전파한다. event stream에 오류가 나왔다는 사실만으로 완료 성공을 보고하지 않는다. `ModelExecutorDrainFailure`는 실패한 invocation을 보존하며 Runtime은 이를 quarantine한다. 실제 Account/Text manifest의 Linux contract 테스트와 실계정 서비스 테스트는 다르다. [최신 검토](../../../docs/production/IMPLEMENTATION_REVIEW.md)를 따른다.
