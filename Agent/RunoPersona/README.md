# RunoPersona

인물의 성향, 상대와의 관계, 함께한 사건을 바탕으로 다음 행동과 반응을 고른다. `turn`은 한 번만 계산한다. 대화가 이어지면 같은 결과에서 `reaction(to:)`를 읽는다. Swift 6.2와 Foundation만 필요하다. 모델 호출, 장기 기억 저장, 도구 실행, 화면 표시는 호스트가 선택한다.

## 선택 방법

- Git 루트에서 제품 `RunoPersona`만 선택하거나 이 폴더를 로컬 Swift 패키지로 추가한다. 같은 모듈을 두 번 연결하지 않는다.
- 배우와 주제에는 앱의 고유 ID 또는 열거형을 사용한다. 세계는 계정과 초기화 세대까지 구분하는 값이어야 한다. 말투나 외형을 바꿔도 기록의 소유자는 바꾸지 않는다.
- `SharedEpisode`에는 완료가 확정된 사건의 시각, 세계 안에서 유일한 순번, 실제 참가자만 전달한다. 목격자, 대화 예시, 예정된 행동은 참가자로 넣지 않는다. 철회나 정정이 있으면 앱에서 유효한 판을 골라 보낸다.
- `available`은 지금 제안할 수 있는 장소나 행동이다. `reunionAt`에는 실제 만난 장소만 전달한다. 사용자가 고른 목적지나 예정된 만남을 도착으로 간주하면 안 된다.
- `relationship`은 이번 만남의 관계다. 기본값은 또래인 `.peer`다. 동행자라면 `.companion`, 업무상 상대를 응대한다면 `.professional`을 전달한다. 관계만으로 과거 만남을 추정하지 않는다.

```swift
import Foundation
import RunoPersona

let guide = Persona(actor: "guide", interests: ["studio", "stage"], initiative: .explore)
let past = SharedEpisode(world: "account-1/world-2", revision: 7,
                         at: Date(timeIntervalSince1970: 100),
                         participants: ["guide", "traveler"], topic: "studio")
let turn = guide.turn(with: "traveler", relationship: .companion,
                      in: "account-1/world-2", through: 7,
                      at: Date(timeIntervalSince1970: 120),
                      available: ["studio", "stage"], episodes: [past])
// turn.move == .invite("stage")
// turn.memory?.topic == "studio"
// turn.reaction() == .reminisce
// turn.reaction(to: .waiting) == .listen
```

## 관계와 회상

`relationship`은 이번 대화에서 맡은 역할이다. `history`는 두 사람이 함께한 이력의 요약이고 `memory`는 지금 언급할 사건 한 건이다. 예를 들어 자주 오던 손님이 새 주제를 골랐다면 손님을 알아보면서도 지난 활동을 굳이 꺼내지 않을 수 있다.

```swift
let next = guide.turn(with: "traveler", relationship: .companion,
                      in: past.world, through: 7, at: Date(timeIntervalSince1970: 120),
                      available: ["studio", "stage"], episodes: [past], recall: .sameTopic)
// next.history?.episodeCount == 1
// next.history?.topics == ["studio"]
// next.move == .invite("stage")
// next.memory == nil
// next.reaction() == .exploreTogether
```

- `episodeCount`는 중복을 뺀 사건 수, `topics`는 두 사람이 함께한 주제의 집합이다. 종류 수는 `topics.count`로 읽는다. 같은 시각이라도 순번이 다르면 별개 사건이다. `firstAt`과 `lastAt`은 관찰한 양 끝 시각이다. 그 차이로 실제로 함께 보낸 시간을 계산할 수 없다.
- `history`는 전달된 기록과 허용 주제 범위에서만 유효하다. 주제별 최신 사건만 주면 횟수와 시각도 그 자료에 한정된다. 여러 날에 걸친 만남을 구분하려면 앱이 보존한 날짜별 기록을 사용한다. `nil`은 근거가 없거나 기록이 충돌한 경우다. 초면이라고 단정하지 않는다. 제안할 관심사가 없어도 허용된 공동 이력은 읽을 수 있다.
- 정정·삭제 뒤에는 원장에서 유효한 사건을 다시 읽어 계산한다. 이전 요약에 새 값을 더하지 않는다. 앱은 반복 방문에 맞춰 안내를 줄이거나 인사를 바꿀 수 있다. 자주 만났다는 이유로 역할을 바꾸거나 개인 정보 접근을 허용하지 않는다.

## 판단 순서

1. 같은 세계에서 기준 시각과 순번을 넘지 않는 사건만 고른다. 같은 순번의 같은 사건은 한 번만 센다. 내용이 충돌하면 이력과 회상을 비우고 제안을 보류한다.
2. 현재 허용한 주제 중 두 사람 모두 참여한 사건만 주제별로 남긴다. 허용하지 않은 주제는 다른 제안에 곁들이는 회상에서도 제외한다. 시각이 같으면 더 큰 순번을 사용한다.
3. 현재 장소에서 함께한 일을 확인할 수 있으면 `.acknowledge`로 응답한다. 이동은 제안하지 않는다.
4. 그 외에는 인물의 관심사와 허용 목록의 교집합을 사용한다. `.explore`는 처음이거나 가장 오래된 활동, `.familiar`는 최근 함께한 활동, `.routine`은 지정된 순서를 우선한다. 동점은 관심사 순서로 정한다. 후보가 없으면 `.listen`이다.
5. 제안한 주제의 근거를 먼저 사용한다. 없으면 기본값인 `.anySharedTopic`은 최근의 다른 공동 경험을 한 건 반환하고 `.sameTopic`은 회상을 생략한다. 발화는 그 사건의 실제 주제와 제안을 구별해야 한다.

## 행동과 반응

위 예시에서 두 사람은 작업실을 함께 방문했고, 인물은 무대를 제안한다. 이유를 설명하거나 답을 기다릴 때도 제안과 근거는 그대로다.

| 호스트가 전달한 시점 | [반응 규칙](Sources/RunoPersona/PersonaReaction.swift) |
| --- | --- |
| 첫마디 `.opening` | 공동 경험이 없으면 성향에 따라 함께 탐색하기, 도움 제안, 차례 나누기를 고른다. 경험이 있으면 관계에 따라 추억을 나누거나 다시 만난 상대를 반기거나 함께 기뻐한다. |
| 설명 `.explanation` | 제안이 있을 때만 그 이유를 설명한다. 응대자는 안심시키고 탐색형 동행자는 기대를 표현한다. |
| 회상 `.recalling`과 답장 `.acknowledged` | 호스트가 별도 원장에서 확인한 사건을 보여 줄 때와 답장을 확정했을 때만 전달한다. 이 신호로 새 기억을 만들지 않는다. |
| 기다림 `.waiting`과 속도 조절 `.pause` | 상대의 말을 기다리거나 안심시킨다. 행동을 수락하거나 실행하지 않는다. |

행동이 `.listen`이면 모든 시점에서 듣기만 한다. 호스트가 반응에 맞는 문구와 동작을 직접 고르거나 [생성형 대화의 현재 장면](../RunoPackage/docs/AGENT_MANAGEMENT.md#캐릭터의-현재-장면)에 필요한 근거만 전달한다. 사용자 감정이나 친밀도 점수를 추론하지 않는다.
