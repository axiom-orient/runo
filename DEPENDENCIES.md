# 의존성과 출처

Runo 자체 코드의 저작권 표시는 [NOTICE](NOTICE)를 따른다. 별도의 이용 허락을 추가하지 않는다. 포함된 타사 자료의 고지는 각각 유지한다.

- [Lino 출처와 변경 이력](Providers/Lino/NOTICE)
- [LiteRTNative 고지](Providers/LiteRTNative/NOTICE) · [라이선스](Providers/LiteRTNative/LICENSE)
- [편집 정책 고지](Agent/RunoPackage/Sources/RunoManager/ResponsePolicies/NOTICE.md) · [원본 묶음](Agent/RunoPackage/Sources/RunoManager/ResponsePolicies/Attribution.zip) · [Prose Polish 원문](Agent/RunoPackage/docs/sources/prose-polish-suite/LICENSE)

## SwiftPM

[Package.resolved](Package.resolved)에 있는 판본의 저장소 최상위 고지다. 소비 앱에서 다른 판본을 해석하거나 바이너리를 재배포하는 경우 해당 판본과 번들에 포함된 하위 구성 요소의 고지를 별도로 확인한다.

| 패키지 | 버전 | 관계 | 최상위 표시 | 원문 |
| --- | --- | --- | --- | --- |
| eventsource | 1.6.1 | transitive | MIT | [LICENSE.md](https://github.com/mattt/EventSource/blob/c3c9534a38895f13a6fd929ea18619c97f889631/LICENSE.md) |
| mlx-swift | 0.33.0 | direct | MIT | [LICENSE](https://github.com/ml-explore/mlx-swift/blob/7ede4fd6d05f63305c1c0ebf4f8c1909a637c574/LICENSE) |
| mlx-swift-lm | 3.33.0 | direct | MIT | [LICENSE](https://github.com/ml-explore/mlx-swift-lm/blob/ca661dc6885f8603e911746838b60d312439a368/LICENSE) |
| swift-asn1 | 1.7.6 | transitive | Apache-2.0 | [LICENSE.txt](https://github.com/apple/swift-asn1/blob/811e7af3a1829600a9bc34e03ff70d2e849c28c7/LICENSE.txt) · [NOTICE.txt](https://github.com/apple/swift-asn1/blob/811e7af3a1829600a9bc34e03ff70d2e849c28c7/NOTICE.txt) |
| swift-cmark | 0.9.0 | transitive | Multiple · see COPYING | [COPYING](https://github.com/swiftlang/swift-cmark/blob/08ddb528923cc1a6527e02b7a1aee9e516ca749a/COPYING) |
| swift-collections | 1.7.7 | transitive | Apache-2.0 + Runtime Library Exception | [LICENSE.txt](https://github.com/apple/swift-collections/blob/1fafba0208bc3daf47ecd707fc41d2f40c4337e7/LICENSE.txt) |
| swift-crypto | 4.5.2 | transitive | Apache-2.0 | [LICENSE.txt](https://github.com/apple/swift-crypto/blob/da9d28d69ebe3894b18376c8f2395c2f37b8448f/LICENSE.txt) · [NOTICE.txt](https://github.com/apple/swift-crypto/blob/da9d28d69ebe3894b18376c8f2395c2f37b8448f/NOTICE.txt) |
| swift-huggingface | 1.0.1 | direct | Apache-2.0 | [LICENSE](https://github.com/huggingface/swift-huggingface/blob/84ced3d4fa31b1bc8c74f420d346f690cb6b0f35/LICENSE) |
| swift-jinja | 3.2.1 | transitive | Apache-2.0 | [LICENSE](https://github.com/huggingface/swift-jinja/blob/3104efda56131c37dda52e9142f02cc2425c02e6/LICENSE) |
| swift-markdown | 0.9.0 | direct | Apache-2.0 + Runtime Library Exception | [LICENSE.txt](https://github.com/swiftlang/swift-markdown/blob/25cb61d3482054b09ae76ca4f281b1bfe7fe5a43/LICENSE.txt) · [NOTICE.txt](https://github.com/swiftlang/swift-markdown/blob/25cb61d3482054b09ae76ca4f281b1bfe7fe5a43/NOTICE.txt) |
| swift-numerics | 1.1.1 | transitive | Apache-2.0 + Runtime Library Exception | [LICENSE.txt](https://github.com/apple/swift-numerics/blob/0c0290ff6b24942dadb83a929ffaaa1481df04a2/LICENSE.txt) |
| swift-syntax | 603.0.2 | transitive | Apache-2.0 + Runtime Library Exception | [LICENSE.txt](https://github.com/swiftlang/swift-syntax/blob/79e4b74a295b6eb74a8b585e3a39d29e70c1dbd1/LICENSE.txt) |
| swift-transformers | 1.4.0 | direct | Apache-2.0 | [LICENSE](https://github.com/huggingface/swift-transformers/blob/402a8a1105f52038b0949d9596981fc9e32bed17/LICENSE) |
| yyjson | 0.13.0 | transitive | MIT | [LICENSE](https://github.com/ibireme/yyjson/blob/6447536015f3d600f3d65323b10976103b337ca7/LICENSE) |

## 바이너리 참조

소스에는 아래 URL과 SHA-256만 선언되어 있다. 프레임워크와 모델 가중치는 이 소스 묶음에 포함하지 않는다. [매니페스트](Package.swift)의 플랫폼 조건을 따른다.

- [CLiteRTLM](https://github.com/google-ai-edge/LiteRT-LM/releases/download/v0.20.1/CLiteRTLM.xcframework.zip) · `f7f688d9e76d3648a947f1fa750b4435798fedb6aa15d02df617ead4ef5c9d28`
- [CLiteRTLM_mac](https://github.com/google-ai-edge/LiteRT-LM/releases/download/v0.20.1/CLiteRTLM_mac.xcframework.zip) · `218b155de9ec297c208033d53644250f535daba7f2338e7830eac4f7c8315095`
- [inference_engine](https://github.com/Liquid4All/leap-sdk/releases/download/v0.11.0-4-SNAPSHOT/inference_engine.xcframework.zip) · `ff3f676d2de7ac8f1c70e87ba167149b5f1ab6f697141dc39f2a96aef787b98f`
- [LeapSDK](https://github.com/Liquid4All/leap-sdk/releases/download/v0.11.0-4-SNAPSHOT/LeapSDK.xcframework.zip) · `3fd32171f3961d37d065aca3ab0cac682ade30f7bcef6df58bdf298308eeacad`
