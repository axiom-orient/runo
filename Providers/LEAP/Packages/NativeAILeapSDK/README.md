# NativeAILeapSDK

LEAP 0.11.0-4-SNAPSHOT의 현재 고정한 `LeapSDK`와 `inference_engine` binary declarations를 소유한다. 현재 upstream release는 프리릴리스다. 하위 SDK 호환 경로는 없다.

SwiftPM product는 두 형제 framework를 함께 연결한다. SwiftPM/Xcode가 각 framework를 embed/sign하며, 이전 nested dylib 서명 script는 사용하지 않는다. Root Git 배포는 동일 URL/checksum을 그대로 선언한다.

이 package는 download, residency, inference, cancellation 또는 unload를 소유하지 않는다. 모델 수명은 LEAPProvider와 host LocalBackend가 소유한다. 정확한 URL/checksum은 [Package.swift](Package.swift)가 정본이며 실제 동작은 별도 검증한다.

The local SwiftPM package declares Swift tools 6.2, iOS 17 and macOS 15. In the pinned ARM64 XCFrameworks, the Mach-O deployment minimums for iOS device, iOS Simulator and macOS are 17.0 / 17.0 / 15.0 for `inference_engine` and 15.0 / 15.0 / 12.0 for `LeapSDK`. Their SDK versions are 26.5 and 26.4 respectively, not deployment minimums. The combined binary minimums for these slices are iOS 17 and macOS 15. The [root distribution](../../../../docs/PACKAGING.md#지원-버전과-기능) separately declares Swift tools 6.3, iOS 17 and macOS 26. These declarations and load commands do not establish runtime or inference compatibility.

현재 고정된 최신 snapshot은 upstream에서 LFM3 아키텍처 지원을 명시한다. LEAP SDK는 개발이 중단된 상태이며 이후 SDK 배포본은 확인되지 않았다. LFM3 QAD의 모델 핀·정적 연결과 실제 추론 검증 범위는 [실행 범위](../../../../docs/production/QUALIFICATION.md)을 따른다.
