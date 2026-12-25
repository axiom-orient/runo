# FolioReadingAgent

Runo의 개인 지식 질문은 Folio에서 사용자가 선택한 구절을 기본 입력으로 쓴다. 실제 iPhone의 호스트 앱이 자료함 접근 권한과 원문 판본을 확인한다. 이 제품은 자료함을 생성하거나 저장하지 않는다. Runo 루트와 이 패키지 중 한 곳에서만 가져온다.

## 계정의 소유자

[Runo 앱](../../Apps/Runo/RunoApp.swift)에서는 `FolioReadingAgent(account:selection:)`과 `.host`로 대화에 사용하는 [ChatGPTAccountSession](../../Providers/ChatGPT/Account/README.md)과 설정의 모델 선택을 공유한다. 사용자가 입력창 위의 구절을 확인하고 화살표를 한 번 누를 때만 생성한다. 기기 모델도 기존 런타임을 사용한다. 아래는 모델 선택을 직접 관리하는 별도 호스트가 계정만 주입하는 예다.

```swift
import ChatGPTAccount
import FolioReadingAgent

func readingService(using account: ChatGPTAccountSession) -> FolioReadingAgent {
    FolioReadingAgent(account: account)
}
```

- 주입받은 세션은 호스트에서 로그인한다. Folio 앱은 위 객체를 `installReading(in:using:)`에 전달한다. 읽기 기능은 세션을 새로 만들거나 로그아웃하지 않는다. 연결을 해제하면 읽기 모델 선택만 해제한다.
- 독립 앱은 앱 단위로 공유하는 기본 생성자를 쓴다. 저장된 연결이 없으면 기본 호출은 멈춘다. 사용자가 새 등록을 선택한 경우만 `connect(allowRegistration: true, present:)`를 사용한다.
- 두 경우 모두 연결과 전송은 별개다. 승인된 계정의 모델 목록에서 하나를 선택한다. 로그인 세대가 바뀌면 목록부터 다시 확인한다.

## 원문과 판단

호스트는 선택한 1~3개 구절의 ID와 본문을 전달한다. `readCurrent`에서 전송 직전과 응답 직후 같은 순서로 접근 권한과 현재 판본을 재확인한다. Folio에서는 `WikiWorkspace.readKnowledgeEvidence(_:)`를 사용한다. 본문 바이트가 바뀌면 결과를 버린다. 요청은 매번 새로 만들고 고정 지시와 질문, 순번과 본문만 포함한다.

기본은 사용자가 선택한 ChatGPT 구독 모델이다. 명시적인 기기 모델 요청은 짧은 설명과 명시된 차이에 한정한다. 자동 대체, 도구 호출, 저장은 없다. 모델의 구절 번호와 연속 인용을 대조한 뒤 사용자가 결론을 검토한다. 직접 자료함 검색 권한이 필요한 관리형 에이전트는 [승인 도구](../FolioAgentTools/README.md)를 사용한다. 두 경로를 한 요청에 겹쳐 실행하지 않는다.
