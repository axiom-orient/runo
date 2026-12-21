# RunoChatUI

[대화 방식과 기억](../../docs/API.md#대화-방식과-장기-기억)은 앱에서 결정한다. `initialResponse` 기본값은 일반 대화다. 캐릭터를 처음 만들 때 `initialResponse: try AgentResponseConfiguration(character: profile)`을 전달한다. 이미 있는 Agent의 설정을 덮어쓰지 않는다. 두 방식을 동시에 쓰면 서로 다른 `agentID`를 사용한다. 장기 기억이 필요 없으면 `knowledgeOwnership: .conversationOnly`를 선택한다.

채팅·설정·대화 기록을 제공한다. 소비 앱이 선택한 모델만 `ModelProviderRegistry`에 등록한다. 이 패키지는 특정 모델 엔진, 로그인 SDK, 지식 저장소에 의존하지 않는다. 여러 엔진과 계정을 한꺼번에 등록하려면 [RunoUIIntegration](../Integration/README.md)을 선택한다.

## MLX만 사용하는 앱

아래 예시는 iOS 17 이상과 Apple Silicon Mac의 macOS 26 이상을 대상으로 한다. Git 패키지에서 아래에 직접 import한 제품을 선택한다. 로컬 소스 패키지를 사용하면 [UI/Chat](Package.swift)과 [Providers/MLX](../../Providers/MLX/Package.swift) 및 각 패키지의 필수 의존성만으로 구성할 수 있다. Git 패키지와 같은 모듈의 로컬 사본을 섞지 않는다.

```swift
import Foundation
import LanguageModelRuntime
import MLXProvider
import ModelArtifactStore
import ModelHub
import Runo
import RunoChatUI

@MainActor
func makeChat(at directory: URL, model: MLXModel, bytes: UInt64,
              minimumMemoryBytes: UInt64) throws -> AgentUIController {
    let root = directory.appendingPathComponent("models/mlx", isDirectory: true)
    let store = try ModelArtifactStore(rootURL: root)
    let runtime = MLXTextRuntime(store: store,
        specificationsPersistenceURL: root.appendingPathComponent("catalog.json"))
    let connector = try MLXHubModelProviderConnector(runtime: runtime)
    let id = MLXHubModelProviderConnector.modelID(model)
    let providerID = connector.descriptor.id
    let choice = AgentUILocalModel(
        id: id, title: model.repositoryID, providerID: providerID,
        repositoryID: model.repositoryID, revision: model.revision,
        downloadBytes: bytes, minimumMemoryBytes: minimumMemoryBytes,
        pinnedModelID: id)
    return try AgentUIController(
        dataStore: .directory(directory),
        providers: ModelProviderRegistry([connector]),
        initialProvider: ModelProviderSelection(providerID: providerID, modelID: id),
        localModels: [choice],
        modelInstaller: HubModelInstaller(backends: [connector]),
        residentReleases: [providerID: { try await runtime.unload() }])
}
```

앱이 디렉터리와 고정된 모델 리비전, 권장 메모리 기준을 전달한다. 컨트롤러는 화면을 다시 그릴 때마다 생성하지 않고 앱에서 보관한다. `RunoView(controller:)`로 표시한다. 설치에는 네트워크가 필요하다. 설치 후 추론은 로컬 파일을 사용한다. 별도의 서버 제공자를 등록하지 않았으므로 모델이 준비되지 않아도 외부 AI에 질문을 보내지 않는다. 도구의 네트워크 권한은 앱이 별도로 제한한다.

## 소유권

연결·설치가 끝났을 때 대화, 첨부 자료, 초안과 선택한 모델이 그대로인 경우에만 사용자가 요청한 전송을 이어 간다. 다른 창이 대화 기록이나 기본 모델을 바꿨다면 요청을 중단하고 초안을 보존한다. 이때 현재 상태를 다시 읽고 사용자가 전송을 결정한다. 모델의 설치 여부는 현재 대화의 고정된 모델 ID를 기준으로 표시한다.

- `residentReleases`에는 이 컨트롤러가 해제해도 되는 모델만 전달한다. 다른 화면에서 빌린 런타임이나 `LocalBackend`가 해제하는 모델은 등록하지 않는다.
- `RunoView`는 백그라운드 전환, iOS 메모리 경고, 심각한 발열을 전달한다. 별도 화면을 쓰는 앱은 같은 상황에서 `await controller.releaseLocalModels()`를 호출한다. 모델 전환 중 시작한 해제와 기기 경고가 겹치면 진행 중인 같은 요청을 기다린다. 이미 끝난 해제 기록을 새 요청에 재사용하지 않는다. 실패한 제공자는 자동으로 재시도하지 않는다. `releaseError`를 표시하고, 사용자의 다시 시도에서만 `await controller.releaseLocalModels(retryingFailure: true)`로 실패한 제공자를 다시 요청한다.
- 대화의 모델을 바꿀 때 대상과 다른 등록 모델을 먼저 해제한다. 실패하면 새 모델을 실행하지 않는다. 기록을 열 때는 세션·승인·복구 상태를 함께 반영한다.
- 앱이 별도 지식 저장소를 관리하면 `knowledgeOwnership: .externalKnowledgeBase`를 지정한다. [FolioAgentTools](../../Knowledge/FolioAgentTools/README.md)처럼 개인 지식 범위가 지정된 도구를 등록하면 외부 지식 모드가 기본이며 도구 호출이 가능한 기기 내 모델을 사용한다. 기존 Agent의 지식 소유자가 다르면 열기를 거부한다. 일반 구성에서 옵션을 생략하면 기존 설정을 보존하고 새 Agent에는 로컬 기억을 사용한다.

가장 최근 답변이 완료되면 ‘이 답변의 스킬 읽기 기록’에서 해당 구간에 저장된 스킬 이름과 읽기의 성공·실패 건수를 확인할 수 있다. 현재 설치 목록은 이 기록을 사용 상태로 표시하지 않는다. 이름이 같은 스킬을 삭제하고 다시 가져와도 지난 답변의 기록은 그대로다. 첨부 대상이나 판본이 달라지면 이전 답변은 보존하고, 첨부가 다시 일치할 때까지 읽기 기록을 표시하지 않는다. 스크립트 실행이나 앱 변경 여부는 이 기록에 포함되지 않는다. 직전 사용자 메시지나 별도 답변 이전의 기록은 포함하지 않는다. AI가 답변에서 스킬을 언급한 것과 저장 결과는 서로 다르다. 호출과 결과를 맞출 수 없는 경우에는 이 기록을 표시하지 않는다.

중단된 대화는 처음 첨부한 자료와 판본이 현재 화면과 일치할 때만 이어 갈 수 있다. 모델을 준비하는 사이 다른 자료나 판본으로 바뀌면 이전 요청을 보내지 않는다. 원래 자료로 돌아와도 다시 눌러야 하며, 저장된 대화는 그대로 남는다. 이미 시작된 작업의 결과 확인은 별도다. 대화를 중단해도 이 요청의 변경 완료 기록이 있으면 화면에 알린다. 같은 요청을 다시 보내기 전에 변경 결과를 확인한다. 실행 후 저장 상태를 읽지 못하면 이전 승인은 다시 열리지 않는다. 앱을 다시 열었을 때 이전 대화 목록을 확인하지 못하면 빈 대화로 간주하지 않는다. 첨부가 바뀐 빈 화면은 이전 범위의 확인을 재사용하지 않는다. 다른 범위의 기록으로 첫 목록이 찼다면 내 에이전트와 첨부의 식별자만 저장소에서 한 번 더 확인한다. 기본 저장소는 최근 기록 1,000건을 같은 읽기로 확인하고, 그 범위가 전체라면 이전 요청이 없는 새 첨부에서 전송할 수 있다. 이 읽기를 지원하지 않거나 결과를 확인할 수 없으면 기존 목록에서 원 대화를 찾을 수는 있지만, 여러 쪽에서 후보를 찾지 못했다는 이유로 새 요청을 보내지는 않는다. 확인된 원 대화를 읽지 못해도 새 요청을 보내지 않는다. 같은 대화의 상태를 읽거나, 저장소에서 그 대화가 없음을 확인해야 다음 동작을 선택할 수 있다. 대화가 없어도 외부 변경이 취소됐다는 뜻은 아니다.

## 설정 충돌

설정의 원본은 Agent 작업 공간에 있다. 화면은 원래 값과 초안을 보관한다. 다른 창에서 같은 파일을 먼저 저장하면 기존 내용을 덮어쓰지 않는다. 저장을 다시 시도하거나, 초안을 버려도 되는지 확인하고 저장된 값을 불러올 수 있다. 여러 파일의 변경은 파일별로 반영하므로 일부만 저장될 수 있다.

[실행 환경과 Apple 기능](../../docs/PACKAGING.md#지원-버전과-기능) · [설정 API](../../docs/API.md#설정-저장)
