# 캐릭터 대화와 행동

2026-12-14 · Runo 구조 검토와 적용 근거

인물의 성격은 **어떤 사실을 알 수 있고, 지금 무엇을 제안하며, 상대가 거절할 때 무엇을 하지 않는지**로 드러난다. 앱에서 이미 가진 사건 원장과 게임 규칙을 유지한다. 모델이 필요한 대화만 선택한 제공자로 보낸다.

## 실제 경로와 보완점

일반 업무도 선별한 기억을 쓸 수 있다. 캐릭터는 장기 기억을 끄고 현재 장면만으로 대화할 수 있다. [설정 선택표](API.md#대화-방식과-장기-기억)를 기준으로 같은 실행 경로에서 조립한다. 기억에 저장한 사용자 발언, 문서의 인용문과 두 사람이 실제로 함께한 사건은 각각 근거의 의미가 다르다.

| 책임 | 확인한 경로 | 판단과 변경 |
| --- | --- | --- |
| 오래 유지할 원칙 | [AgentWorkspace](../Agent/RunoPackage/Sources/RunoManager/AgentWorkspace.swift) | Soul, 사용자 선호, 선택형 로컬 기억과 응답 설정을 새 대화 시작 시 같은 잠금 안에서 읽는다. 직접 편집한 파일에도 크기 한도를 적용한다. 기존 대화는 시작 시점의 판을 유지한다. |
| 성격과 말투 | [AgentCharacterProfile](../Agent/RunoPackage/Sources/RunoManager/Response/AgentCharacterProfile.swift) | 기존 성격·관계·예시·언어별 목소리를 유지한다. 다른 지역의 예시와 교정 요청에 캐릭터 설정이 섞이지 않도록 기존 선택 규칙을 사용한다. |
| 현재 장면 | [AgentCharacterScene](../Agent/RunoPackage/Sources/RunoManager/Response/AgentCharacterScene.swift) | 인물과 대화 ID를 대조하고 한 차례의 배역·목표·관계·기분과 근거 한 건을 추가한다. 공동 참여, 개인 참여, 목격, 전언을 구분한다. |
| 기억의 출처 | [MemoryScope](../Agent/RunoPackage/Sources/RunoMemory/Context/MemoryContext.swift) · [Folio](../Knowledge/FolioAgentTools/README.md) | 선택형 장기 기억의 검색 경계는 인물·사용자·공간이다. 일반 채팅 기록이나 모델이 만든 요약을 실제 사건으로 자동 승격하지 않는다. 외부 원장이 있으면 필요한 사건만 읽는다. |
| 행동과 반응 | [RunoPersona](../Agent/RunoPersona/README.md) | 성향과 허용한 선택지에서 행동을 고른다. 같은 사건에도 동행자, 업무상 응대하는 인물, 또래의 반응이 다르다. 반응을 바꿔도 제안과 참여 기록은 유지한다. |
| 모델 요청과 복구 | [요청 구성](../Agent/RunoPackage/Sources/RunoExecution/AgentLoop/AgentLoopRequestBuilder.swift) · [복구](../Agent/RunoPackage/Sources/RunoExecution/Recovery/ModelInvocationRecovery.swift) | 현재 장면의 설명만 모델 지침에 추가한다. 복구용 원본은 사용자 메시지와 함께 저장한다. 실제 요청과 복구 시 같은 방식으로 과거 장면과 원본 식별값을 부가 데이터에서 제외한다. |

## 연구를 적용한 기준

아래 연구는 설계의 근거다. 논문의 성능 수치를 이 라이브러리나 소비 앱의 평가 결과로 해석하지 않는다. arXiv 링크는 공개 원고를 가리킨다.

| 연구 | 반영한 결정 |
| --- | --- |
| [DualMem·RoleMemo, 2026년 12월 공개 원고](https://arxiv.org/abs/2612.06745) | 사건과 인물이 해석하는 의미를 나눈다. 같은 구매를 점원은 재방문으로, 동행은 함께 장 본 일로 해석할 수 있다. 감정과 해석을 영수증에 덧쓰지 않는다. |
| [ReverieMem, 2026년 11월 수정 원고](https://arxiv.org/abs/2606.25632) · [ERABAL](https://arxiv.org/abs/2409.14710) | 인물별로 알 수 있는 사실을 먼저 제한한다. 마을 전체 사건을 모델에 전달하고 말하지 말라고 지시하는 방식은 피한다. |
| [역할 일관성 연구 종합, EMNLP Findings 2026](https://aclanthology.org/2026.findings-emnlp.625/) · [MREval, ACL Findings 2026](https://aclanthology.org/2026.findings-acl.1175/) | 인물의 정체성, 기억 선택, 지식 경계, 실제 행동을 따로 확인한다. 말투 예시와 이름만으로 행동 일관성을 판단하지 않는다. |
| [PHASE-Tree](https://arxiv.org/abs/2608.06975) · [ArcANE, EMNLP 2026](https://aclanthology.org/2026.emnlp-main.1998/) | 인물의 지속적인 특성과 현재 장면의 변화를 분리한다. 현재 기분이나 배역이 바뀌어도 Soul과 예전 대화를 다시 쓰지 않는다. |
| [REMP, EMNLP Findings 2026](https://aclanthology.org/2026.findings-emnlp.602/) · [RoleBreak](https://arxiv.org/abs/2609.16614) | 첫 만남, 반복 방문, 상대 변경, 차례가 지난 뒤의 응답을 분리해서 관찰한다. 장시간 음성 연기 품질은 별도 과제로 남는다. |
| [LongMemEval](https://arxiv.org/abs/2410.10813) · [LoCoMo](https://arxiv.org/abs/2402.17753) | 최근 사건 몇 건에 의존하면 오래된 유효 기록이 사라진다. 장소와 참가자로 먼저 좁히고 시각·순번으로 정렬한다. 근거가 없거나 시점이 맞지 않으면 회상하지 않는다. |
| [Generative Agents](https://arxiv.org/abs/2304.03442) · [DREAM](https://arxiv.org/abs/2608.05170) | 관찰·기억·다음 행동을 구별한다. 사용자가 고른 목적지를 실제 방문이나 활동 완료로 기록하지 않는다. |
| [Orchestrated Reality](https://arxiv.org/abs/2606.16014) · [DolphinBench](https://arxiv.org/abs/2609.24971) | 응답 문구와 외부 효과를 분리하고 실제 행동 결과로 검토한다. 모델은 게임 원장이나 사용자 동의를 직접 수정할 수 없다. |

## 반복해서 만나는 상대

[Relational State Memory](https://arxiv.org/abs/2612.00020)는 협업 관계의 해석과 사건 근거를 함께 평가한 공개 원고다. [OP-Bench](https://aclanthology.org/2026.emnlp-main.1168/)는 관련 없는 기억을 꺼내거나 같은 내용을 되풀이하는 문제를 다룬다. 이를 참고해 [공동 이력과 지금 말할 사건](../Agent/RunoPersona/README.md#관계와-회상)을 분리했다. 연구가 모든 앱에 통하는 친밀도 기준을 제시한 것은 아니다.

가령 학습 앱은 이전 연습 횟수에 맞춰 설명을 줄이고, 상담 앱은 같은 횟수에도 업무상 거리를 유지할 수 있다. 앱이 정한 역할과 확인된 기록을 유지하려면 방문 횟수만으로 신뢰나 호감을 올리지 않아야 한다. 같은 주제의 회상을 이미 보여 줬는지는 앱이 관리한다.

## 어느 시점까지 유효한가

| 판단 | 적용한 기준 |
| --- | --- |
| 장면과 발화 | [한국어 공감 연구](https://aclanthology.org/2025.sicon-1.6/)는 모호한 관계 단서와 과도한 공감을, [PERC](https://aclanthology.org/2026.findings-eacl.172/)는 화자별 문맥 구분을 다룬다. 사용자의 표현을 인물 본인의 감정이나 관계의 증거로 저장하지 않는다. |
| 분기와 장기 기억 | [대화 분기 사례](https://openai.github.io/openai-agents-python/beta/sessions/advanced_sqlite_session/)와 [장기 기억의 범위](https://github.com/langchain-ai/docs/blob/main/src/oss/concepts/memory.mdx)를 참고했다. Runo는 복사한 과거 메시지의 저장 여부를 원래 대화에서 판단한다. 분기 이후 직접 쓴 말은 분기한 대화에서 선택한다. |
| 과거 사건과 현재 선택 | [LongMemEval](https://github.com/xiaowu0162/LongMemEval)은 지식 갱신과 답변 보류를 구분한다. [Graphiti](https://github.com/getzep/graphiti)는 사실의 유효 기간을 관리한다. Runo에서는 호스트가 시각과 순번을 확인한 사건만 제공하고 실제 행동 직전에 선택이 유효한지 다시 확인한다. |

## 적용 순서

1. 앱에서 현재 계정·세계·시점의 유효한 사건만 선택한다. 정정·취소·삭제는 원장을 소유한 앱이 처리한다.
2. 모델 없이 결정할 수 있는 상호작용은 [행동 선택](../Agent/RunoPersona/README.md)으로 처리한다. 인물마다 다른 관심 순서와 행동 원칙을 지정한다. 대사·그림·언어·타이밍은 앱에서 정한다.
3. 생성형 응답이 필요하면 [현재 장면 API](../Agent/RunoPackage/docs/AGENT_MANAGEMENT.md#캐릭터의-현재-장면)에 선택한 사건과 목표를 전달한다. 장면 데이터는 승인된 전송 범위에 맞춘다. 대화 내용 자체에는 이전 발언이 남을 수 있다.
4. 실제 이동·예약·구매는 사용자의 선택을 받은 앱이 기존 작업 경로에서 수행한다. 캐릭터가 설명한 의도와 도구 실행 영수증을 구분한다.

## 남은 한계

`RunoPersona`는 기억을 쓰거나 모델을 호출하지 않는다. 같은 입력을 다시 주면 같은 제안을 한다. 현재 장면의 출처 ID는 호스트가 보증하며 SDK가 외부 원장을 재확인하지 않는다. 자유 대화의 사실성, 장기적인 성격 일관성, 한국어 학습 효과는 실제 사용 환경에서 별도로 평가해야 한다.
