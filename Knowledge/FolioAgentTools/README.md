# FolioAgentTools

사용자가 고른 구절의 질문은 [FolioReadingAgent](../FolioReadingAgent/README.md)가 기본이다. 아래 도구는 에이전트가 허용된 자료함을 직접 검색할 때만 선택한다. 이 도구를 연결하면 기본 지식 소유권은 외부 지식 저장소로 정해진다.

앱이 연 자료함에서 Runo Agent가 승인받은 기록만 읽는다. Folio가 자료와 인용을 관리하고 Runo가 승인과 대화 기록을 관리한다. 동기화, 쓰기, 삭제, 모델 설치를 시작하지 않는다.

## 설치

Swift 6.3, iOS·iPadOS 17 또는 Apple Silicon Mac의 macOS 27 이상이 필요하다. [Folio 0.8.0](https://github.com/axiom-orient/Folio/blob/v0.8.0/Package.swift)의 `FolioCore`만 사용한다.

앱에 로컬 Swift 패키지 `Knowledge/FolioAgentTools`, `UI/Chat`, 필요한 모델 제공자를 추가한다. 같은 소스 트리의 Runo 모듈을 사용한다. [묶어서 추출하는 방법](../../docs/PACKAGING.md#source-package-closures)을 참고한다. 앱이 직접 가져오는 `FolioCore`도 같은 Git URL과 버전으로 연결한다. Runo Git 루트에는 이 제품을 포함하지 않는다.

## 문서 한 개 허용하기

앱에서 연 `FolioSession`과 그 세션의 문서를 전달한다. 모델은 도구 호출이 가능한 기기 내 모델을 명시한다. 앱이 모델 준비와 자료함 닫기를 담당한다.

```swift
import Foundation
import FolioCore
import FolioAgentTools
import LanguageModelRuntime
import Runo
import RunoDomain
import RunoManager
import RunoChatUI

@MainActor
func makeKnowledgeChat(session: FolioSession, document: FolioDocument,
                       providers: ModelProviderRegistry, selection: ModelProviderSelection,
                       directory: URL, userID: String,
                       response: AgentResponseConfiguration = .standard) throws -> AgentUIController {
    let binding = try AgentMemoryBinding(agentID: "folio", mode: response.conversationMode,
                                         userID: userID, namespace: "reading")
    let reads = try FolioAgentTools(session: session, scope: .document(document), binding: binding)
    return AgentUIController(dataStore: .directory(directory), providers: providers,
                             initialProvider: selection, knowledgeOwnership: .externalKnowledgeBase,
                             initialResponse: response, agentID: "folio", toolPacks: [reads])
}
```

| 승인할 동작 | 결과 |
| --- | --- |
| `folio_search` | 원문에서 단어를 검색해 출처와 확인한 인용문을 받는다. 의미 검색과 자료함 전체의 진단 정보, 내부 핸들은 노출하지 않는다. |
| `folio_find` | 저장된 개념과 주장 검색. 같은 이름은 결과의 참조 ID로 구분한다. |
| `folio_read` | 기록을 읽거나 그 기록에 속한 근거 ID로 원문을 확인한다. `quotationVerified`가 참인 경우에만 인용한다. |
| `folio_query` | 한 기록의 관계와 근거를 조회한다. `nextCursor`가 있으면 같은 조건으로 이어서 읽는다. `complete`가 거짓이면 전체 결과로 간주하지 않는다. |

## 권한과 수명

- 관리형 대화에는 `binding`이 필요하다. 기존에 `session`과 `scope`만 전달했다면 위 예시처럼 계정과 Agent, 모드, 공간을 명시한다. 이 값은 승인 대상과 대화를 구분한다. 실제로 볼 수 있는 문서는 앱이 연 자료함과 `scope`로 결정한다. 같은 자료함 전체를 두 인물에게 허용하면 두 인물 모두 거기 있는 자료를 읽을 수 있다.

- 앱이 자료함 전체를 허용할 때만 `.workspace`를 선택한다. 모델은 문서 ID를 지정하거나 범위를 바꿀 수 없다. 문서 한 개만 허용한 경우 자료함 공통 관계 사전과 진단 메시지를 모델에 전달하지 않는다.
- 기본 권한은 현재 열려 있는 세션에 한정된다. 다시 열어도 같은 대화를 이어야 한다면 앱이 계정과 자료 위치에 결속한 UUID를 `sourceBinding`으로 제공한다. 계정이나 위치가 바뀌면 새 값을 사용한다. Folio가 확인하는 자료함 접근 권한은 별도로 필요하다.
- 앱은 계정별로 Runo 대화 저장 위치를 분리한다. 승인한 조회 결과는 대화에 남을 수 있다. 도구 제거는 과거 기록을 삭제하지 않는다. 문서 판이나 권한 범위가 달라지면 도구를 새로 만들고 새 대화를 시작한다.
- `AgentManager`는 이 도구가 있는 동안 원격 모델을 배제한다. 직접 실행기를 호출하거나 별도 도구로 결과를 내보낼 때는 앱이 승인과 외부 전송을 통제한다. 외부 전송이 금지된 구성에는 네트워크 도구도 등록하지 않는다.
