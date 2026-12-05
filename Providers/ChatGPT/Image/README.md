# ChatGPTImage

Text·SSE·model catalog·ModelCore·ModelRuntime에 의존하지 않는 raw 이미지 service SDK입니다. 유일한 공통 service dependency는 [Account/Auth](../Account/README.md)입니다.

```swift
import ChatGPTAccount
import ChatGPTImage

let client = try ChatGPTImageClient(account: account)
let generated = try await client.generate(.init(
  prompt: "투명 배경의 파란 새 한 마리",
  background: .transparent
))
// 사용자가 제공한 실제 PNG bytes를 전달합니다.
let input = ChatGPTImageContent(mimeType: "image/png", data: pngData, filename: "input.png")
let edited = try await client.edit(.init(images: [input], prompt: "새의 색만 초록색으로 바꾼다."))
```

`ChatGPTImageContent`가 request/result bytes를 소유합니다. Agent의 `ModelBinaryContent` 변환은 [Image adapter](../../../Agent/RunoPackage/Packages/ChatGPTImageCapability/README.md)에만 있습니다. 파일·사진 권한·저장·artifact publication·승인·UI는 raw SDK 책임이 아닙니다.

공백 원문은 background 문장을 붙이기 전에 거부합니다. 크기/PNG 구조/입력 개수/출력 bytes의 한도는 `ChatGPTImageLimits`와 기존 public `ChatGPTImageClient` aliases가 소유합니다. 구조 검사는 이미지 의미·닮음·실제 alpha 조건의 성공 보증이 아닙니다.

기본 **요청 모델**은 `gpt-image-2.6-flare`입니다. host는 `model: .gptImage26Sunburst`를 명시할 수 있습니다. 2.0이나 API key 경로로 자동 우회하지 않습니다. 구독 endpoint·`background=auto`와 배경 의도의 prompt 보존은 유지합니다. `requestedModelID`와 서버가 실제로 보고한 `observedModelID`는 다릅니다. 서버가 버전을 반환하지 않으면 요청 이름만으로 실제 2.6 사용을 확정하지 않습니다.

client 초기화의 `model`은 기본값입니다. 개별 생성·편집 request의 `model`로 한 건만 변경할 수 있으며, 생략하면 client 기본값을 사용합니다. client의 `requestedModelID`는 기본 모델을, 결과의 `requestedModelID`는 그 요청에 실제 전송한 모델명을 뜻합니다. 요청별 변경은 client의 기본값이나 다른 요청을 바꾸지 않습니다.

## GIF 요청

```swift
let animation = try await client.generate(.init(
  prompt: "바람에 흔들리는 종이 연, 고정 카메라, 자연스럽게 반복, 글자 없음",
  background: .opaque,
  outputFormat: .gif,
  animation: .init(frameCount: 9, frameDurationMilliseconds: 200),
  model: .gptImage26Sunburst
))
// animation.image에는 원래 GIF bytes와 image/gif MIME이 들어갑니다.
// animation.gifMetadata는 실제 container의 프레임 수·크기·지연 정보입니다.
```

PNG가 기본이며 기존 호출은 그대로 사용할 수 있습니다. GIF 요청은 Codex의 flattened `output_format`, `frame_count`, `frame_duration_ms` 필드로 전달합니다. 프레임 수는 2–16, 지연은 20–2000ms로 제한합니다. 투명 GIF 요청은 현재 받지 않습니다. GIF의 서명·프레임 경계·trailer·출력 bytes·총 decoded pixel 예산과 LZW 코드·색상 인덱스·프레임별 픽셀 수를 검사합니다. PNG를 GIF로 바꿔 성공 처리하지 않습니다. 압축 데이터 검사는 실제 움직임·인물 일관성의 품질 보증이 아닙니다.

다른 `ChatGPTImageServing` 구현의 결과를 검사할 때는 `ChatGPTImageGIFMetadata.inspect(bytes)`로 같은 container·예산 검사를 재사용할 수 있습니다. Agent adapter는 Apple Image I/O에서 각 프레임의 pixel decode·크기·alpha도 검사하고 원본 GIF bytes를 artifact로 전달합니다. 실제 움직임·인물 일관성은 별도 미검증입니다. raw request부터 Agent artifact까지의 수정·검사 범위는 [이미지 연결 검증](../../../docs/verification/current/image-wiring-20261202/README.md)에 기록합니다.

**실제 구독 GIF는 BLOCKED_SERVICE입니다.** 2026-12-02의 Flare 두 요청에 이어 Sunburst도 한 건만 실제 요청해 HTTP 400과 GIF 비활성 진단을 관찰했습니다. 원본 GIF와 실제 2.6 모델 사용은 확인하지 못했습니다. [Flare 실측](../../../docs/verification/current/image-26-gif-20261202/README.md)과 [이번 Sunburst 실측·Agent 연결 수정](../../../docs/verification/current/image-wiring-20261202/README.md)을 구분합니다. 명시적인 GIF 비활성 응답은 현재 `serviceRejected`로 전달하며 입력 오류로 오인하거나 자동 재생성하지 않습니다.

`ChatGPTImageFailure`는 안정적인 code/message와 선택적 HTTP status/request ID/제한된 code/reason만 반환합니다. 전체 오류 response body는 보존하지 않습니다. 403은 서비스 거부로 구분합니다. raw client가 반환하지 못한 remote effect는 Agent adapter에서 `outcomeUnknown`으로 처리할 수 있으며, 성공 여부가 불명확한 요청을 자동 재실행하지 않습니다.

[Agent Current](../../../Agent/RunoPackage/docs/IMPLEMENTATION_STATUS.md) · [manifest](Package.swift) · [검증](../../../docs/verification/README.md). codec 검사는 실제 이미지 생성/편집 성공을 대체하지 않습니다.

## 독립 실행·완료

Image는 Account만 의존하며 Text/Agent/MCP를 요구하지 않는다. generate/edit의 HTTP 소비는 성공·오류·취소 모두 transport completion을 확인한다. drain 중 취소를 성공 반환하지 않는다. 원격 이미지 생성의 부재나 rollback을 보장하지 않으며 Agent adapter는 기존 outcomeUnknown 분류와 artifact publication 경계를 유지한다. custom transport에는 관리형 invocation 구현이 필요하다.


## 실패한 로컬 종료의 보존

`transportFailure` + `responseCode == "local_completion_unproved"`는 HTTP 요청의 로컬 종료를 증명하지 못했다는 뜻이다. client와 복사본들은 같은 quarantine를 공유하며 이미 실패한 모든 invocation을 보존한다. 새 generate/edit는 dispatch 전에 거절한다. 정상 종료가 증명된 parse/HTTP 오류에는 이 영구 차단을 적용하지 않는다.

이 결과를 자동 retry, 새 client 생성, 다른 모델/provider 선택으로 우회하지 않는다. host는 실패한 client를 유지하고 별도의 native 복구/프로세스 종료 정책으로 처리해야 한다. 이 원칙은 원격 효과의 존재·삭제·과금을 보증하지 않는다.


기존 subscription endpoint/profile과 로그인 소유권을 보존했다. 이번 계정의 GIF 거절을 관찰했으며 PNG 생성/편집의 live 품질이나 실제 alpha는 이번에 다시 검사하지 않았다. `.transparent`는 요청 의도이며 결과의 투명도를 보장하지 않는다. [보존한 리서치와 qualification 제한](../../../docs/production/RESEARCH.md)을 확인한다.
