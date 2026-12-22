# Runo 작업 안내

[캐릭터 대화와 연구 근거](docs/CHARACTER_AGENTS.md) · [모델 없는 행동 결정](Agent/RunoPersona/README.md) · [AgentManager 장면 API](Agent/RunoPackage/docs/AGENT_MANAGEMENT.md#캐릭터의-현재-장면)

[현재 구현](docs/IMPLEMENTATION_STATUS.md) · [패키지와 버전](docs/PACKAGING.md) · [API](docs/API.md) · [구현 검토](docs/production/IMPLEMENTATION_REVIEW.md)

[승인과 복구 예제](Examples/AgentExample/README.md)는 외부 계정 없이 실행할 수 있다. 작업 트리의 에이전트는 [스킬 조립](docs/API.md#스킬-실행과-도구-연결)과 [모델 없이 실행하는 핵심 검사](Agent/RunoPackage/docs/VERIFICATION.md)를 기준으로 확인한다. 아래 버전 기록과 [현재 출시 판단](docs/production/QUALIFICATION.md)의 적용 범위를 구분한다.

- 모델 실행만 필요하면 Runtime과 해당 제공자를 선택한다. 채팅을 직접 조립할 때는 [RunoChatUI](UI/Chat/README.md), 기본 제공자를 함께 쓸 때는 [RunoUIIntegration](UI/Integration/README.md)을 사용한다.
- 기본 조립에는 동의가 필요한 서버 경로가 포함된다. 기기 내 추론만 허용할 때는 `server: nil`과 `account: nil`을 사용한다. 기기 전용으로 제한한 데이터는 독립 Lino의 자동 경로로 보내지 않는다.
- Agent가 승인·대화·복구를 관리한다. 지식 소유자는 하나만 지정한다. 제공자 제거와 외부 작업의 결과 확인은 별개다.
- [FolioAgentTools](Knowledge/FolioAgentTools/README.md)는 앱이 추가하는 읽기 전용 패키지다. FolioCore 0.8.0을 사용할 때는 iOS 17 또는 macOS 27 이상과 도구 호출이 가능한 기기 내 모델이 필요하다.
- [Google Interactions와 Claude Messages](Providers/RemoteText/README.md)는 각각 선택할 수 있다. 앱에서 허용한 전송 함수가 필요하다. [로컬 예제](Examples/RemoteTextExample/README.md)는 제품에 포함되지 않는다.

[SwiftPM 소스 버전](docs/PACKAGING.md#version-and-release-boundary)은 `0.3.0`이다. 다음 버전부터는 검증한 원격 `main` 커밋에만 태그를 붙인다. [전체 출시 판단](docs/production/QUALIFICATION.md)은 별도로 관리한다. 기존 사용자 대화·계정·승인·미확정 작업과 공유 작업 트리의 변경은 보존한다.
