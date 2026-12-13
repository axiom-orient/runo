# Runo 요구사항과 구현 경계

| 요구 | 수용 기준 | 근거 |
| --- | --- | --- |
| 선택 설치 | 앱은 모델 실행, 채팅, 계정, 지식 기능 중 필요한 제품만 선택한다. | [패키지 구성](../PACKAGING.md) |
| 앱에서 인증하는 원격 모델 | Google과 Claude를 독립적으로 선택한다. 지원하지 않는 자료는 전송하지 않으며 다른 모델의 응답이나 불완전한 도구 호출은 결과로 쓰지 않는다. | [텍스트 모델 계약](../SPEC.md#앱이-직접-인증하는-텍스트-모델) |
| 코어 격리 | 모델 계약과 실행 계층은 구체 제공자, 계정, UI, 지식 시스템을 참조하지 않는다. | [구조](../ARCHITECTURE.md) |
| 사용자 선택 | 기존 대화의 모델과 계정 범위를 유지한다. 전환과 외부 전송에는 사용자 선택과 해당 경로의 권한이 필요하다. | [전환 계약](../API.md) |
| 모바일 실행 | 설치형 모델을 OS 17부터 조립한다. Apple 경로는 OS·SDK·기기 준비 조건을 모두 확인한다. | [지원 버전](../PACKAGING.md#지원-버전과-기능) |
| 승인과 복구 | 승인 후 다른 실행기를 호출하지 않는다. 결과가 불확실하면 실행을 반복하지 않고 원래 호출을 확인한다. | [Agent 규격](../../Agent/RunoPackage/docs/SPEC.md) |
| 설정 저장 | 파일별로 원본과 현재 값을 비교하고, 충돌하면 편집 중인 내용을 보존한다. | [설정 저장](../../UI/Chat/Sources/RunoChatUI/AgentUISettings.swift) |
| 지식 | 일반·캐릭터 모드와 독립적으로 장기 기억을 끄거나, 고정 메모 또는 승인된 검색 저장소 하나를 선택한다. Folio 0.8.0의 개인 지식은 앱이 허용한 범위에서 승인 후 기기 내 모델로 조회한다. | [지식 소유권](../../Agent/RunoPackage/Sources/RunoManager/AgentDefinition.swift) · [조회 범위](../../Knowledge/FolioAgentTools/README.md) |
| 화면 | 공통 채팅, 기록, 설정, Skill 편집과 한국어·영어 표시를 제공한다. 앱이 화면과 계정의 수명을 정한다. | [통합 UI](../../UI/Integration/README.md) |

[현재 구현](../IMPLEMENTATION_STATUS.md)과 [출시 판단](QUALIFICATION.md)은 별도로 관리한다. 초기 요구는 [설계 입력](../design-input/README.md)에 남아 있다.
