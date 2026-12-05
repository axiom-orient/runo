# ChatGPTImageCapability

독립 [ChatGPTImage](../../../../Providers/ChatGPT/Image/README.md)를 Runo의 승인·effect·artifact·복구 경계에 연결합니다. `images.generate/edit`, catalog list/read/run, layers plan/render, 선택 effect skills를 제공합니다. Text provider에는 의존하지 않습니다.

## 명시적 조립

```swift
import Runo
import ChatGPTAccount
import ChatGPTImage
import ChatGPTTextProvider
import ChatGPTAgent
import ChatGPTImageCapability

let imageClient = try ChatGPTImageClient(account: account)
let imageCapability = ChatGPTImagesCapability(client: imageClient)
let imageIntents = ChatGPTImageSkills.makeIntentRouter(client: imageClient)
let agent = try await ChatGPTAgentFactory.make(
  account: account,
  dataStore: .directory(appDataURL),
  id: "main", name: "Main", soul: "정확하게 작업한다.",
  additionalCapabilities: [imageCapability],
  skillIntentService: imageIntents
)
// default recipes가 필요할 때만, host가 소유한 해당 Agent의 SkillLibrary에 설치합니다.
// try await ChatGPTImageSkills.installDefaultSkills(into: skillLibrary)
```

이 예시는 Text+Image host입니다. 같은 capability는 로컬 Text provider를 사용하는 일반 AgentManager/kernel에도 주입할 수 있습니다. image raw 호출만 필요한 앱은 이 package 대신 ChatGPTImage만 사용합니다. 기존 host intent router가 있다면 `registerDefaultHandlers(on:client:)`로 필요한 handlers를 결합하고 기존 router를 덮어쓰지 않습니다.

도구 등록, intent handler 등록, default recipe 설치는 서로 다릅니다. `installDefaultSkills(selected: false)`는 설치된 recipe의 선택 상태를 바꾸는 것이지 이미지 도구를 끄는 플래그가 아닙니다. authority는 항상 기존 kernel에 있습니다.

## 결과와 실패

`images.generate`와 `images.edit`는 선택적 `model`, `output_format`, `frame_count`, `frame_duration_ms`를 받습니다. 모델명은 `gpt-image-2.6-flare` 또는 `gpt-image-2.6-sunburst`입니다. 모델을 생략하면 주입한 client의 기본값을 유지합니다. PNG가 기본이며 GIF의 프레임·지연 기본값은 9·200ms입니다. 편집 입력은 계속 실제 PNG이고, 출력 GIF를 입력 PNG로 자동 변환하지 않습니다. 투명 GIF와 PNG 요청의 프레임 옵션은 dispatch 전에 거절합니다.

```json
{
  "prompt": "고정 카메라에서 고개를 작게 끄덕이는 종이 새, 자연스럽게 반복, 글자 없음",
  "model": "gpt-image-2.6-sunburst",
  "output_format": "gif",
  "frame_count": 9,
  "frame_duration_ms": 200,
  "output_filename": "paper-bird.gif"
}
```

이는 도구의 인자 예시이며 실제 생성 결과가 아닙니다. GIF 원본과 `image/gif` MIME·`.gif` 파일명을 보존합니다. artifact metadata의 `requestedModelID`와 `observedModelID`를 구분하며, 기존 `model` 키는 요청 모델명이라는 뜻을 `modelMeaning`으로 명시합니다. custom client가 요청 모델을 보고하지 않고 도구 인자에도 모델이 없으면 기본 이름을 지어내지 않고 null로 둡니다. GIF metadata의 프레임 수·지연은 원본에서 다시 읽으며 `motionVerification`은 `not_run`입니다. 이미지는 구조·프레임 decode·크기·alpha 관찰을 통과해도 실제 움직임이나 의미까지 검증된 것이 아닙니다.

서비스의 GIF 거절은 기존 4xx 실패로 전달하며 PNG·다른 모델·API key·웹으로 자동 우회하지 않습니다. [현재 연결 검증](../../../../docs/verification/current/image-wiring-20261202/README.md)과 [이전 구독 endpoint의 실제 거절](../../../../docs/verification/current/image-26-gif-20261202/README.md)을 구분합니다.

provider의 성공만으로 작업 완료를 선언하지 않습니다. 구조/alpha 검사, semantic review, artifact commit을 구분합니다. `structural_only`/`needs_repair`는 요청의 모든 조건을 만족했다는 뜻이 아닙니다. preflight·명시 4xx 거부와, 5xx/transport/응답 해석 실패의 `outcomeUnknown`을 구분합니다. 후자는 같은 paid effect의 안전한 자동 retry 증거가 아닙니다.

카탈로그는 31개 prompt와 19개 category의 source→generator→bundled resource 관계를 유지합니다. WebP 예시는 새 생성 결과가 아닙니다. 레이어 plan은 source digest/canvas/back-to-front order를 결속하고 render는 호출당 한 후보만 만듭니다. alpha PNG가 재조합 원본이고 chroma PNG는 projection입니다. 자동 segmentation이나 가려진 원본의 정확한 복원은 보장하지 않습니다.

[IMAGE_PROMPTS](IMAGE_PROMPTS.md) · [IMAGE_LAYERS](IMAGE_LAYERS.md) · [Agent Current](../../docs/IMPLEMENTATION_STATUS.md) · [통합 검사](../../../../Qualification/ChatGPTCompositionChecks/README.md). attribution과 runtime PromptSources/Resources를 보존합니다.
