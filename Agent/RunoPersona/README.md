# RunoPersona

앱이 확인한 사건에서 인물이 지금 할 말을 고른다. 결과는 초대, 함께한 일에 대한 응답, 듣기 중 하나다. 결과가 나와도 장소, 영수증, 학습 진도는 달라지지 않는다. Swift 6.2와 Foundation으로 동작하며 모델, 데이터베이스, UI 의존성이 없다.

## 선택 방법

- Git 루트에서 제품 `RunoPersona`만 선택하거나 이 폴더를 로컬 Swift 패키지로 추가한다. 같은 모듈을 두 번 연결하지 않는다.
- 배우와 주제에는 앱의 고유 ID 또는 열거형을 사용한다. 세계는 계정과 초기화 세대까지 구분하는 값이어야 한다. 말투나 외형을 바꿔도 기록의 소유자는 바꾸지 않는다.
- `SharedEpisode`에는 완료가 확정된 사건의 시각, 세계 안에서 유일한 순번, 실제 참가자만 전달한다. 목격자, 대화 예시, 예정된 행동은 참가자로 넣지 않는다. 철회나 정정이 있으면 앱에서 유효한 판을 골라 보낸다.
- `available`은 지금 제안할 수 있는 장소나 행동이다. `reunionAt`에는 실제 만난 장소만 전달한다. 사용자가 고른 목적지나 예정된 만남을 도착으로 간주하면 안 된다.

```swift
import Foundation
import RunoPersona

let guide = Persona(actor: "guide", interests: ["studio", "stage"], initiative: .explore)
let past = SharedEpisode(world: "account-1/world-2", revision: 7,
                         at: Date(timeIntervalSince1970: 100),
                         participants: ["guide", "traveler"], topic: "studio")
let turn = guide.turn(with: "traveler", in: "account-1/world-2", through: 7,
                      at: Date(timeIntervalSince1970: 120),
                      available: ["studio", "stage"], episodes: [past])
// turn.move == .invite("stage"), turn.memory?.revision == 7
```

## 판단 순서

1. 같은 세계에서 기준 시각과 순번을 넘지 않는 사건만 고른다. 같은 순번의 내용이 충돌하면 회상과 제안을 모두 보류한다.
2. 현재 허용한 주제 중 두 사람 모두 참여한 사건만 주제별로 남긴다. 허용하지 않은 주제는 다른 제안에 곁들이는 회상에서도 제외한다. 시각이 같으면 더 큰 순번을 사용한다.
3. 현재 장소에서 함께한 일을 확인할 수 있으면 `.acknowledge`로 응답한다. 이동은 제안하지 않는다.
4. 그 외에는 인물의 관심사와 허용 목록의 교집합을 사용한다. `.explore`는 처음이거나 가장 오래된 활동, `.familiar`는 최근 함께한 활동, `.routine`은 지정된 순서를 우선한다. 동점은 관심사 순서로 정한다. 후보가 없으면 `.listen`이다.
5. 제안한 주제의 근거를 먼저 사용한다. 없으면 가장 최근의 다른 공동 경험을 한 건만 반환한다. 발화는 그 사건의 실제 주제와 제안을 구별해야 한다.

앱에서 문구와 동작을 직접 연결하거나, 선택한 한 사건을 [AgentManager의 현재 장면](../RunoPackage/docs/AGENT_MANAGEMENT.md#캐릭터의-현재-장면)에 전달할 수 있다. 모델이 응답해도 실제 행동의 승인·수행·확정은 기존 호스트 계약을 따른다.
