# LEAP host 설정

이 문서는 LeapSDK를 실제 iOS app에 연결하는 consumer 절차다. provider behavior는 [PROVIDERS](PROVIDERS.md)와 package source, 실행 evidence는 [QUALIFICATION](QUALIFICATION.md)이 정본이다.

## 모델 준비와 호출

고정 파일·revision·크기·digest는 LEAPProvider source manifest가 소유한다. Host는 source manifest가 정의한 값을 사용하고, 외부 cached model을 import할 때 검증 결과를 확인한다. Agent 생성 자체가 download를 시작하지 않는 경로에서는 host가 prepare/import를 명시적으로 호출한다. 아래 코드는 host가 modelStoreURL, cachedModelDirectory와 dataStore를 준비했다고 가정한다.

```swift
import Runo
import ModelArtifactStore
import LEAPProvider

let owner = LeapRuntime(store: try ModelArtifactStore(rootURL: modelStoreURL))
let prepared = try await owner.importModel(.qad, from: cachedModelDirectory)
let runtime = try await owner.makeTextRuntime(prepared)
let agent = try Agent(modelRuntime: runtime, storage: dataStore.storage)
let result = try await agent.run("Reply briefly.")
try await runtime.shutdown()
try await owner.unload()
```

오류·취소 경로에서도 stream drain과 wrapper shutdown 뒤 resident owner의 unload를 기다린다. Borrowed runtime을 닫았다는 이유로 resident가 해제됐다고 판단하지 않는다.

## iOS host integration

LEAP 0.11.0-4-SNAPSHOT은 `LeapSDK`와 `inference_engine`을 형제 framework로 제공한다. 두 framework를 product 의존성으로 연결하고 SwiftPM/Xcode의 embed/sign을 사용한다. 이전 nested dylib 서명 script는 제거했다. 실제 app bundle의 codesign 검증과 실행을 확인한다.

Background download callback은 LeapBackgroundDownloads.handleEvents(for:completionHandler:)로 전달한다. Voice model, XcodeGen input과 실기기 test는 [LEAP DeviceQualification](../../../Providers/LEAP/DeviceQualification/README.md)에 있다. Text model, voice model, background completion, device process-death와 실제 audio quality는 각각 별도 qualification이다.

기본 text manifest는 LFM3 1.7B QAD Q4_0입니다. 별도 voice 모델은 LFM2.5 Audio를 사용합니다. SDK는 upstream deprecated이며, 정확한 LFM3 QAD 체크포인트는 iPhone 15에서 실제 두 턴 대화를 확인했습니다. 다른 기기/OS와 전체 취소·해제는 별도 검증입니다. [현재 의존성·검증 경계](../../../docs/PACKAGING.md#current-dependencies--2026-12-04)를 따릅니다.
