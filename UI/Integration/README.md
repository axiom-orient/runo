# Runo 공통 채팅·설정 UI

`onDevice`가 새 Agent를 만들 때 `initialResponse`로 일반 또는 캐릭터 설정을 전달할 수 있다. 기존 Agent는 저장된 설정을 유지한다. [기억 선택과 접근 범위](../../docs/API.md#대화-방식과-장기-기억)를 참고한다.

채팅 화면과 컨트롤러는 [RunoChatUI](../Chat/README.md)가 제공한다. 이 패키지는 기본 제공자·인증 동작·모델 목록을 조립하고 기존 `import RunoUIIntegration` 사용법을 유지한다. MLX만 사용하려면 `RunoChatUI`에서 필요한 제공자만 등록한다.

기본 조립의 배포 하한은 iOS 17과 macOS 26이다. Apple 시스템 모델은 OS 26 이상에서만 등록한다. 모델이 준비되었는지는 등록 후 별도로 확인한다. OS 26 미만에서는 설치형 모델을 사용할 수 있다.

**기기 내 추론만 허용할 때** `AgentUIController.onDevice(dataDirectory: directory, account: nil, server: nil)`을 사용한다. `onDevice`의 기본값에는 동의가 필요한 서버 경로도 포함된다.

Folio를 쓰는 앱에서는 [FolioAgentTools](../../Knowledge/FolioAgentTools/README.md)를 별도 패키지로 추가하고 `knowledgeOwnership: .externalKnowledgeBase`, `account: nil`, `server: nil`, `toolPacks: [reads]`를 전달한다. 이 조합은 iOS 17, macOS 27 이상에서 도구를 호출할 수 있는 기기 내 모델을 사용한다. 동기화는 앱이 결정한다.

`Runo`는 라이브러리다. 선택형 `RunoUIIntegration` product가 **채팅, 대화 기록, 설정, 온보딩, 계정 연결 UI**를 제공한다. 외부 앱은 아래 공통 View를 그대로 넣는다. 앱마다 별도 채팅·설정 화면을 구현하지 않는다.

```swift
import Foundation
import SwiftUI
import RunoUIIntegration
import ChatGPTAccount

@MainActor
struct AIContent: View {
    @State private var controller: AgentUIController

    init(directory: URL) throws {
        let account = try ChatGPTAccountSession(
            credentialNamespace: "com.example.myapp.ai"
        )
        _controller = State(initialValue: try .onDevice(
            dataDirectory: directory,
            account: account
        ))
    }

    var body: some View { RunoView(controller: controller) }
}
```

Root 패키지에서 `RunoUIIntegration`과 직접 사용하는 `ChatGPTAccount` product를 선택한다. `account`는 선택 사항이다. 기본 조립은 온디바이스·무료 AI를 등록하며 `account`를 전달하면 ChatGPT도 연결한다. 무료 AI를 제외하려면 `server: nil`을 전달한다. `RunoView`의 기본 화면은 **AI 채팅**이다. 사용자·AI 메시지, 후속 대화, 새 대화, 대화 기록과 설정 진입을 라이브러리가 그린다. 특정 문서 제목·샘플 데이터·문서 편집 도구는 기본값이 아니다.

새 기본 설정은 준비된 온디바이스를 먼저 사용한다. 로컬 준비가 필요하면 무료 AI의 실제 수신처를 표시하고 전송 동의 한 번으로 보존한 질문을 보낸다. API 키·계정 연결·모델 다운로드는 무료 AI의 선행 조건이 아니다. 최초 Agent 생성에서만 준비된 기본 경로를 선택한다. 저장된 실행 경로는 준비 상태가 바뀌어도 유지하며, 다시 열기·연결 해제·오류를 이유로 다른 AI로 자동 전환하거나 요청을 자동 재실행하지 않는다. 전환은 사용자가 직접 선택한다. 원격 모델 카탈로그는 해당 경로를 사용할 때 확인하므로 준비된 로컬 대화가 원격 조회를 기다리지 않는다. [서버 연결 계약](../../Providers/Lino/README.md).

복원하거나 선택한 대화의 준비 상태는 그 대화에 고정된 provider를 따른다. 새 대화는 Agent 정의의 provider 상태를 사용한다. 다른 AI의 준비 상태가 전송 버튼에 남지 않도록 같은 상태 조회 결과에서 다시 계산한다.

채팅의 짧은 메뉴에서 Soul·Skills·계정/모델로 바로 이동한다. 준비된 AI에서는 바로 대화하고 모델 선택을 강제하지 않는다. Soul은 SOUL.md만 편집한다. USER.md·MEMORY.md·응답 설정은 각각 별도 화면에 남긴다. 앱의 기존 설정 위치에서는 `AgentUISettingsView(controller:)`, 직접 목적 화면을 열 때는 `AgentUISettingsView(controller:destination:)`를 사용한다. 설정과 대화 기록 View는 내부 탐색을 포함하므로 `.sheet { AgentUISettingsView(controller: controller) }`처럼 바로 붙인다. 외부 NavigationStack이나 별도 설정 router를 만들 필요가 없다. 별도 대화 선택 위치에서는 `AgentUIConversationsView(controller:)`를 같은 controller로 사용할 수 있다. 채팅/설정 이동·백그라운드에서도 controller를 유지한다. 기존 Manager/registry가 있으면 명시적 `AgentUIController(manager:agentID:context:initialProvider:providerActions:reconcileEffect:)`에 연결한다. renderer만 필요한 기존 `RunoUI`/`RunoPresentation` 공개 API는 유지한다.

앱에 남는 책임은 scene, 데이터/credential namespace, 허용할 provider·도구·OS 권한이다. 문서나 앱 데이터를 AI에 전달할 때만 `context`를 선택적으로 제공한다. 이는 채팅의 첨부 자료이며 공통 화면의 제목이나 제품 정체성을 바꾸지 않는다. 도구 실행은 Agent의 실제 승인과 effect owner를 사용한다. UI가 파일/OS 권한을 새로 만들거나 미확정 실행을 자동 반복하지 않는다.

설정 authority는 Manager의 SOUL.md·USER.md·MEMORY.md·response와 SkillLibrary다. 문서는 전용 편집기의 저장 조작으로 반영한다. 검증에 실패한 편집 초안은 현재 채팅 설정에 넣지 않으며, 응답 설정은 자동 저장한다. 저장 후 재조회하고 실패 입력을 보존한다. 설정은 새 대화에 적용한다. Skills는 폴더 가져오기·사용 허용·패키지 파일 열기를 제공한다. 목록의 이름을 누르면 SKILL.md가 바로 열리고, 폴더 버튼으로 참고 파일과 관리 조작에 접근한다. SKILL.md와 references/scripts/assets의 지원하는 UTF-8 문서를 개별 편집한다. 가져온 사용자 패키지만 수정·삭제하고 bundle/plugin/web 출처는 읽기 전용이다. 저장은 SkillLibrary의 전체 패키지 충돌 검사와 기존 transaction을 사용하며 다른 파일·선택 상태·기존 실행 snapshot을 보존한다. 바이너리 파일은 목록과 크기를 표시한다. 가져온 Skill은 비선택 상태이며 사용 허용과 성공한 load_skill에 따른 “이 대화에서 불러옴”을 구분한다. 계정은 registry와 준비 조작이 같은 Account를 공유한다. URL 열기나 callback 수신을 로그인 성공으로 표시하지 않는다. iOS의 실제 Safari 인증 완료·status·readiness를 확인한 뒤 보존한 메시지를 이어 보낸다. 계정/모델 화면에서 준비된 제공자나 모델은 한 번 선택하고 돌아온다. 모델 목록은 그 화면에서만 조회하며 별도 확인 버튼을 요구하지 않는다.

[소비 앱 예시](../../Qualification/RunoConsumer/README.md)와 [현재 실행 범위](../../docs/production/QUALIFICATION.md)를 구분한다. 기기별 기능은 [지원 표](../../docs/PACKAGING.md#지원-버전과-기능)를 참고한다.

기본 `.onDevice(...)` 조립은 일반 대화에 LFM3 QAD를 우선 추천한다. 앱이 도구 호출을 요구하면 대화 전용 모델을 추천에서 제외한다. 제공자가 지정된 모델을 설치할 때는 그 제공자에만 조회를 보낸다.

| 실행 | 모델·고정 파일 | 정책 |
| --- | --- | --- |
| LEAP/GGUF | 공식 LFM3 1.7B QAD Q4_0, 1.05 GB | 기본 추천. 정확한 revision·크기·SHA 검증, 기존 native owner 사용. 5 GiB 미만 다운로드 비권장 |
| MLX | LiquidAI LFM3 1.7B 공식 MLX 4/8비트 | 물리 메모리 16 GiB 이상은 8비트, 나머지는 4비트. 5 GiB 미만은 다운로드 비권장 |
| LiteRT | LFM3 1.7B mixed-int4, 2,048토큰 | 모바일용 경량 파일, thinking 끔, 대화 전용. 동일 5 GiB 기준 |
| Apple | Apple Intelligence | 운영체제의 실제 준비 상태 사용 |

MLX 모델은 QAD라는 이름의 GGUF 파일과 다르다. 공식 [QAD Q4_0](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF)는 기존 LEAP/GGUF 경로에 연결한다. MLX·LiteRT 파일을 QAD로 부르지 않는다. [공식 MLX](https://huggingface.co/LiquidAI/LFM3-1.7B-MLX-4bit)와 [LiteRT 모바일 모델](https://huggingface.co/litert-community/LFM3-1.7B-LiteRT)의 현재 revision을 확인해 고정했다. 모델 카드의 Android 수치를 이 라이브러리의 iPhone 실행 증거로 해석하지 않는다.

LEAP은 기존 QAD 연결을 위해 유지한다. MLX 주소 설치의 일반 대화 생성값은 [공식 권장 설정](../../Providers/MLX/README.md#lfm3-생성-설정)을 적용한다.

다운로드는 명시적 조작에서만 기존 HubModelInstaller·ModelArtifactStore를 통해 진행한다. 설치 후에는 같은 파일을 재사용하며 native 캐시는 immutable 모델 밖에 둔다. 완료된 대화에서 AI를 바꾸면 같은 기록·Soul·스킬 snapshot을 유지한다. 응답이 확인된 429는 다른 준비된 AI를 선택해 원 요청을 한 번 재시도할 수 있다. 승인·실행 대기, 미확정 효과, 실패한 drain에서는 전환하지 않는다. 기기 전체 메모리 기준은 모델 추천과 설치에 사용한다. MLX는 iOS 실기기에서 모델을 새로 불러오기 직전에 앱의 가용 메모리와 가중치 크기도 비교한다. 중간 계산과 문맥에 필요한 메모리는 변동된다.

기본 조립은 MLX·LEAP의 해제 동작을 등록한다. 다른 모델로 바뀔 때 또는 기기에서 메모리 회수가 필요할 때 기존 실행의 종료를 기다리고 해당 소유자에게 해제를 요청한다. LiteRT는 기존 실행 종료 경로에서 해제한다. [수명 및 오류 처리](../Chat/README.md#소유권)

UI 문구는 한국어·영어를 지원하며 SwiftUI의 `locale`을 따른다. 지원하지 않는 언어는 영어로 표시한다. 대화·작성한 지침·파일·모델 이름은 번역하지 않는다. 공통 View의 글자 크기는 `xxLarge`까지만 확대한다.
