# SwiftPM distribution

[Runo 0.4.0](https://github.com/axiom-orient/runo/releases/tag/v0.4.0)의 [제품 선택](../SDK.md)과 [도구 연결](API.md#스킬-실행과-도구-연결)을 참고한다. 아래 RemoteText 전용 예제 ZIP은 이전 버전의 자료다.

## 지원 버전과 기능

[루트 매니페스트](../Package.swift)의 배포 하한은 **iOS·iPadOS 17, macOS 26**이다. Swift tools 6.3을 사용한다. [모델 코어](../Model/LanguageModelCore/Sources/LanguageModelCore/Platform.swift)는 Intel Mac 빌드를 거부한다. 하위 패키지가 선언한 더 낮은 macOS 버전은 루트 제품의 지원 버전을 바꾸지 않는다.

| 실행 환경 | 사용 가능한 경로 | Apple 모델의 토큰 처리 |
| --- | --- | --- |
| iOS·iPadOS 17 이상, 26 미만 | Agent, 공통 채팅, 직접 등록한 서버, MLX 등 설치형 모델 | Apple 시스템 모델을 등록하지 않는다. |
| iOS·iPadOS·macOS 26.0~26.3 | 위 경로와 Apple 기기 내 텍스트 생성 | SDK가 문맥 초과를 알리면 한도 오류로 처리한다. 사용량은 비워 둔다. |
| 26.4 이상 | 텍스트 요청의 지침, 대화 기록, 새 질문을 한 번씩 계산한다. | 응답 공간이 없으면 생성 전에 중단한다. 입력 계산값을 응답 사용량에 넣지 않는다. |
| 27 이상, FoundationModels 2 SDK | Apple 도구 제안과 도구 결과를 포함한 대화 | 정상 완료한 생성은 시스템의 입력·출력·총 토큰 수를 전달한다. 도구 인계로 중단된 생성에는 사용량을 채우지 않는다. |

26.4 입력 계산은 Swift 6.3 이상과 해당 API를 포함한 SDK에서 텍스트 요청에 적용한다. 도구가 포함된 요청은 OS 27의 별도 프로필에서 실행하며 SDK의 문맥 한도 오류를 처리한다. 26.4 SDK로 빌드한 앱을 OS 27에서 실행해도 FoundationModels 2 기능은 켜지지 않는다. [Apple 모델 구현](../Providers/AppleSystemModel/Sources/AppleSystemModelProvider/FoundationModelsClient.swift) · [도구 인계](../Providers/AppleSystemModel/Sources/AppleSystemModelProvider/FoundationModelsClient+Tools.swift) · [Apple SDK 변경 내역](https://developer.apple.com/documentation/updates/foundationmodels) · [사용량 정의](https://developer.apple.com/documentation/foundationmodels/languagemodelsession/usage-swift.struct)

- Apple 시스템 모델은 지원 기기에서 Apple Intelligence가 활성화되고 모델이 준비된 경우에만 사용할 수 있다. 사용자가 선택한 다른 모델을 자동으로 바꾸지 않는다.
- MLX는 Apple Intelligence와 별개다. 모델 리비전과 파일 상태, 가용 메모리, 기기 상태를 별도로 확인한다. 배포 하한은 모든 기기에서 특정 모델이 작동한다는 보장이 아니다.
- Vision 인식은 독립 Lino에서 OS 26부터 제공한다. Runo의 `LinoProvider`는 서버 연결용이다.
- [FolioAgentTools](../Knowledge/FolioAgentTools/README.md)는 별도 로컬 패키지다. [FolioCore 0.8.0](https://github.com/axiom-orient/Folio/blob/v0.8.0/Package.swift)을 고정하며 iOS·iPadOS 17, macOS 27부터 연결할 수 있다. Apple 시스템 모델로 도구를 호출하려면 OS 27과 FoundationModels 2 SDK가 필요하다. 그 이전 iOS에서는 도구 호출을 지원하는 설치형 모델을 사용한다. Runo만 사용하는 Mac 앱은 macOS 26을 유지할 수 있다.

## Remote product

The repository root is a package collection, not one runtime or one public API
module. Its root `Package.swift` exposes independent concrete products. The root manifest
defines the selected dependency targets against their existing source paths, so
a remote Git consumer does not traverse `.package(path:)` edges. The product adds
no provider routing, credential state, storage, or runtime lifecycle.

Add the repository once as an SPM dependency and select only the products needed
by each consumer target. Products include `Runo`, `RunoDomain`,
`RunoManager`, `RunoSkills`, `RunoTools`, `RunoSkillsWeb`, `RunoBrowser`, `RunoHTML`, `RunoWeb`, `RunoMemory`, `RunoPersona`, `LanguageModelCore`, `LanguageModelRuntime`,
`ModelArtifactStore`, `ModelHub`, `LinoProvider`, `EmbeddingCore`, `LiteRTProvider`, `LiteRTEmbeddingProvider`, `MLXProvider`, `MLXModelRegistry`, `LEAPProvider`, `ChatGPTAccount`, `ChatGPTText`,
`ChatGPTTextProvider`, `ChatGPTImage`, `ChatGPTImageCapability`,
`GoogleInteractionsProvider`, `ClaudeMessagesProvider`,
`AppleSystemModelProvider`, `ASK`, `RunoUI`, `RunoPresentation`, `RunoChatUI`, and
`RunoUIIntegration`.
App source imports the same concrete module names. There is no app-specific
distribution product or umbrella runtime. Consumer composition stays in the app.

Nested package manifests remain for local development and focused qualification; their source targets
are referenced directly by the root distribution manifest. SwiftPM does not let
a Git URL select an arbitrary nested `Package.swift`. Do not combine remote root
products with source copies of the same leaf packages.

```swift
// Package dependencies
.package(url: "https://github.com/axiom-orient/runo.git", exact: "0.4.0")

// Target dependencies for a managed agent
.product(name: "Runo", package: "runo"),
.product(name: "RunoManager", package: "runo")
```

Core keeps request/event/schema values. Runtime owns invocation lifecycle, Agent
owns approval/effect state, providers own external I/O, and SDK UI owns presentation.
Core and the Agent kernel must not acquire provider, knowledge, UI, or consumer
dependencies. `AppleSystemModelProvider` retains its availability gates; product
selection does not prove device/model availability or inference success.

## Minimal model and UI graphs

`RunoMemory` is optional in both the root manifest and `Agent/RunoPackage`. It uses the existing SQLite projection. Neither `RunoManager` nor the chat UI needs to link it. For Folio, follow the [standalone adapter setup](../Knowledge/FolioAgentTools/README.md). Choose one source per managed conversation.

[RunoPersona](../Agent/RunoPersona/README.md) is a standalone value-only product. Select it from the repository root or use `Agent/RunoPersona` locally. It requires no Agent, provider or model packages. For generated dialogue, configure [RunoManager](../Agent/RunoPackage/docs/AGENT_MANAGEMENT.md#캐릭터의-현재-장면) in the host.

For Google Interactions or Claude Messages, select `LanguageModelCore` for request and message
types, `LanguageModelRuntime` for execution, and the matching provider product. The two adapters
share validation code and have no dependency on each other, the Agent, UI or a network SDK.
The [separate example](../Examples/RemoteTextExample/README.md) uses fixed local replies.
[Download the historical v0.2.3 example source](https://github.com/axiom-orient/runo/releases/download/v0.2.3/Runo-0.2.3-RemoteText.zip)
to try both adapters without resolving the root package's external dependencies.
The archive contains the example, `Providers/RemoteText`, `LanguageModelCore` and `LanguageModelRuntime`.
No library product links the example.

Use `MLXProvider` with `LanguageModelRuntime` and `ModelArtifactStore` for direct inference.
Add `ModelHub` when the host directly uses its installer. [RunoChatUI](../UI/Chat/README.md)
connects the Agent UI to the supplied registry. `RunoUIIntegration` adds the built-in engines and
account connectors. The Apple system connector is registered only on OS 26 or later.

Selecting a product narrows compilation. During dependency resolution SwiftPM can still download
the Git root's shared dependencies, including the LiteRT and LEAP artifacts. The consuming app
owns its lockfile. For text-only builds without those downloads, extract the example archive
and add `Providers/RemoteText` as a local package. Keep the relative paths to `Model` intact.
Select one provider product and omit the example executable. For independent local MLX builds,
use `Providers/MLX` and, if needed, `UI/Chat` with the source package closure below.

## Source package closures

For a local consumer that needs another package combination, use
`tools/package-closure.py` rather than copying one directory. It follows the
actual manifests and preserves the selected graph, lockfiles, resources,
tests, licenses, notices, and relative paths.

```sh
# Run from the repository root. Write output outside the source tree.
python3 tools/package-closure.py \
  --entry Model/NativeLanguageModels \
  --output ../NativeLanguageModels.zip

# The self-contained text example with both adapters and the model runtime.
python3 tools/package-closure.py \
  --entry Examples/RemoteTextExample \
  --output ../Runo-RemoteText.zip

# Runo with the Apple system model.
python3 tools/package-closure.py \
  --entry Agent/RunoPackage \
  --entry Providers/AppleSystemModel \
  --output ../RunoApple.zip

# Chat with a locally installed MLX model and approved Folio reads.
python3 tools/package-closure.py \
  --entry UI/Chat \
  --entry Providers/MLX \
  --entry Knowledge/FolioAgentTools \
  --output ../RunoFolio.zip

python3 tools/package-closure.py \
  --entry Providers/ChatGPT/Text \
  --entry Providers/ChatGPT/Image \
  --output ../ChatGPTTextAndImage.zip

python3 tools/package-closure.py \
  --entry Agent/RunoPackage/Packages/ChatGPTAgent \
  --entry Agent/RunoPackage/Packages/ChatGPTImageCapability \
  --output ../ChatGPTAgent.zip
```

The bundler uses `swift package dump-package` to follow local dependencies.
It rejects existing outputs, symlinks, source-root escapes, and manifests that
change while evaluation is running. `BUNDLE.json` records selected entries,
graph, hashes, and remote dependencies. A source bundle is not a GitHub
release or an external consumer qualification.

Do not add separate copies of shared dependencies from multiple bundles. When
Text and Image are used together, select both in one closure so they share one
ChatGPT Account package and one host-owned account session.

## Version and release boundary

**버전 태그는 원격 `main`에 반영된 커밋에만 붙인다.** 개발과 배포의 기준을 하나로 유지한다.

1. 공개할 코드·테스트·문서·고지를 선별한다. 원본 실행 기록, 개발자 경로, 계정 식별자, 자격 증명, 개인 자료와 빌드 출력은 제외한다. 이미 추적 중인 파일도 확인한다. 태그로 공개되는 전체 Git 트리와 GitHub 자동 소스 압축 파일에는 첨부 ZIP의 필터가 적용되지 않는다.
2. 게시할 파일의 경로·크기·SHA-256으로 루트 `SOURCE_MANIFEST.json`을 갱신한다. 목록 자체만 해시에서 제외한다. 검토한 변경을 `main`에 통합해 푸시한다. 별도 작업 브랜치가 필요했다면 병합 후 `main`의 최종 커밋을 후보로 삼는다.
3. 원격 `main`의 커밋 ID와 검증한 후보가 같은지 확인한다. 해당 리비전을 독립 SwiftPM 소비 패키지에서 확인하고 [판정 범위](production/QUALIFICATION.md)를 검토한다. 후보가 바뀌면 영향을 받는 근거를 다시 확인한다.
4. 그 커밋에 사용하지 않은 새 버전 태그를 붙이고 같은 태그로 GitHub Release를 게시한다. SDK 전용 ZIP이 필요하면 그 커밋에서 추출해 별도 파일 목록과 해시를 제공한다. ZIP을 위해 별도 커밋이나 상시 배포 브랜치를 만들지 않는다.
5. 게시 후 원격 태그가 가리키는 커밋과 소비자의 `Package.resolved`를 대조하고 약속한 제품의 빌드·링크를 확인한다. 게시된 태그를 이동하거나 재사용하지 않는다. 수정이 필요하면 다음 버전으로 배포한다.

**기존 태그 예외**　[v0.3.0](https://github.com/axiom-orient/runo/tree/v0.3.0)은 SDK 파일만 담은 [독립 스냅샷](https://github.com/axiom-orient/runo/commit/f6644804e6830a3cc1971cb6fb265d405abb3621)으로 게시됐다. 해당 구현을 기존 `main` 이력에 통합했으며 태그는 원래 커밋에 유지한다. 이 태그와 `main`은 제품 소스가 같았던 통합 시점에도 테스트·문서·발행 목록의 범위가 다르다. 이후 버전부터 위 절차를 따른다.

Runo `v0.2.3` separates shared history from the episode selected for a response.
Choose `recall: .sameTopic` to avoid recalling an unrelated episode. Existing calls retain their behavior.
Runo `v0.2.2` protects original user messages in branches and rejects turn options without new input.
Runo `v0.2.1` introduced two [optional text adapters](../Providers/RemoteText/README.md)
and tightened validation of streamed output, account changes and server consent.
The adapters use a transport supplied by the host. They do not sign in to consumer accounts.
[Persona decisions](../Agent/RunoPersona/README.md) and [managed conversations](API.md) remain separate products. Managed execution
requires the original session snapshot and a matching response policy. An outdated
policy requires a new session. Reading an outstanding receipt does not load a provider.
See the [qualification scope](production/QUALIFICATION.md) for evidence and limits.

The root distribution graph has no local package dependencies. It targets the
selected modules directly from the repository source tree and declares the current upstream packages. The prior path-based root was rejected by SwiftPM
for tag, branch, and revision requirements and its `0.1.0` tag was withdrawn.
The flattened root references the independent source modules and declares each upstream
binary once. LiteRT text and embedding share the same 0.20.1 binary identity through
`Providers/LiteRTNative`; they keep separate inference and resource owners. Consumers pin
a reviewed source commit or release tag.
Publishing source products does not certify all optional native/live effects.
Publish a semantic release tag only after its qualification scope is reviewed;
do not retarget a published tag.

For a source release, bind the root `SOURCE_MANIFEST.json` to the same Git
revision as the archive. Record the commit and source hashes using the [source identity rules](production/QUALIFICATION.md#source-package-identity).

`swift build` or package tests verify only the executed package/host boundary.
Apple SDK compilation, native callbacks, Keychain, device lifecycle, account
access, and live provider effects have separate gates in
[`production/QUALIFICATION.md`](production/QUALIFICATION.md). A source release
does not convert a remaining native/live gate into PASS. A check workflow does not grant permission to publish.

## Current dependencies · 2026-12-04

Official releases were checked on this date. The manifests and `Package.resolved`
are the dependency authority; model artifacts retain immutable commits and digests.

| Dependency | Pinned release | Primary source |
| --- | --- | --- |
| MLX Swift | 0.33.0 | [Release](https://github.com/ml-explore/mlx-swift/releases/tag/0.33.0) |
| MLX Swift LM | 3.33.0 | [Release](https://github.com/ml-explore/mlx-swift-lm/releases/tag/3.33.0) |
| Swift Hugging Face | 1.0.1 | [Release](https://github.com/huggingface/swift-huggingface/releases/tag/1.0.1) |
| Swift Transformers | 1.4.0 | [Release](https://github.com/huggingface/swift-transformers/releases/tag/1.4.0) |
| LiteRT-LM · text and embedding | 0.20.1 | [Release](https://github.com/google-ai-edge/LiteRT-LM/releases/tag/v0.20.1) |
| LEAP | 0.11.0-4-SNAPSHOT | [Release](https://github.com/Liquid4All/leap-sdk/releases/tag/v0.11.0-4-SNAPSHOT) |
| Swift Markdown | 0.9.0 | [Release](https://github.com/swiftlang/swift-markdown/releases/tag/0.9.0) |
| SwiftMCP | 0.4.2 | [Release](https://github.com/axiom-orient/swiftMcp/releases/tag/0.4.2) |

The existing LEAP text and voice paths keep their pinned prerelease.
[Upstream migration guidance](https://docs.liquid.ai/deployment/on-device/llama-cpp/migrating-from-leap-sdk)
does not establish compatibility for the pinned QAD checkpoint. The LEAP and LinoProvider
development packages declare macOS 15 and 14 respectively. The root distribution uses the
[platform policy](#지원-버전과-기능) above.

The [preset catalog](../UI/Integration/Sources/RunoUIIntegration/AgentUILocalModel.swift)
owns the shared UI's immutable model revisions and memory recommendations.
See [model assembly](../UI/Integration/README.md) and the [MLX-only example](../UI/Chat/README.md).
