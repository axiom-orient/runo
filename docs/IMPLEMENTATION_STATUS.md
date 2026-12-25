# Runo 구현 상태

## SwiftPM 0.4.0

[Runo 앱](../Apps/Runo/RunoApp.swift)은 Folio 자료함을 복원한 다음 그 판본에 대화를 연결한다. UI의 [첨부](../SDK.md#iphone-첨부)를 기존 모델 입력으로 전달한다. 텍스트와 사진이 보충 자료일 때 선택한 구절과 직접 인용을 대조한다. 원격 SDK 소스가 배포 대상이다. 전체 런타임 출시 여부는 [별도 판정](production/QUALIFICATION.md)을 따른다.

## SwiftPM 0.3.0

[공개 태그의 SDK](https://github.com/axiom-orient/runo/releases/tag/v0.3.0)를 `main`에 통합했다. 스킬·도구·브라우저 제품 선택과 원래 ID를 보존하는 영수증 조회를 포함한다. [배포 기준](PACKAGING.md#version-and-release-boundary) · [독립 소비 범위](production/QUALIFICATION.md)

## 2026-12-21 · 승인 결과와 실제 모델의 상태

승인·거절·충돌·프로세스 중단에서 외부 파일과 SQLite를 재조회했다. 직접 실행과 관리형 복구는 원래 호출 ID로 영수증을 읽는다. 소비 앱의 채팅 확인은 현재 요청의 답변과 저장된 판본을 대조한다. Apple 지정 스킬은 모델 인계까지 도달했다. 실제 모델 응답과 현재판의 WebKit·설치 앱은 [출시 판단](production/QUALIFICATION.md)에서 보류했다.

## 2026-12-20 · 소비 프로그램 관찰

로컬 파일 생성과 승인 복원, 프로세스 종료 후 미확정 작업의 재실행 차단을 확인했다. 호스트 지정 스킬은 실제 파일에서 읽어 요청에 넣었다. 모델 답변과 화면 동작은 [실행 결과](production/QUALIFICATION.md)에 별도로 기록했다.

## 2026-12-20 · 작업 트리의 에이전트

- 관리형 실행은 선택한 스킬과 등록한 도구를 고정한다. 실행 직전에 권한과 취소 상태를 확인한다. 미확정 변경은 자동으로 재실행하지 않는다.
- 스킬의 보조 파일을 여러 번 나누어 읽을 수 있다. Apple 도구 이력도 공통 형식으로 다음 위치와 오류 상태를 전달한다. 채팅 화면은 호출과 결과가 일치할 때만 읽기를 집계한다.
- 브라우저는 각 탐색의 대기와 취소를 분리한다. 진행 중인 JavaScript가 중단되면 [세션 교체 규칙](../Agent/RunoPackage/docs/SPEC.md#브라우저-중단과-세션-교체)을 적용한다.
- 웹 스킬은 탐색과 스크립트 응답을 따로 기다린다. [종료 처리](production/IMPLEMENTATION_REVIEW.md)는 취소된 호출의 지연 응답을 버린다. 실제 WebKit과 소켓 검사는 호스트에서 차단됐다.
- [현행 판정과 실행 증거](production/QUALIFICATION.md)는 핵심 동작, 선택형 연동, 실제 모델을 구분한다. 아래 버전은 배포 이력이다.

## 2026-12-14 · SwiftPM 0.2.3

[RunoPersona](../Agent/RunoPersona/README.md#관계와-회상)가 두 사람의 공동 이력을 요약한다. 지금 제안한 주제에 맞는 사건만 회상할 수 있다. 검사 기록은 소스 패키지와 로컬 실행에 한정한다. 전체 출시 상태는 **BLOCKED**다.

## 2026-12-14 · SwiftPM 0.2.2

[소스 배포](PACKAGING.md#version-and-release-boundary) 대상은 `v0.2.2`이다. 분기에서 복사한 과거 발화의 기억 저장을 막고, 자동 이어쓰기와 대기 해제 시 새 장면을 적용하는 조건을 명확히 했다. 검사 기록은 해당 소스와 검사 범위에만 적용한다. [전체 출시 판단](production/QUALIFICATION.md)은 **BLOCKED**다.

| 영역 | 현재 구현 | 확인할 소스 |
| --- | --- | --- |
| 실행 | 모델 계약, 실행 수명, 대화 기록, Agent 승인과 복구를 분리한다. | [구조](ARCHITECTURE.md) |
| 외부 연결 | ChatGPT가 계정과 응답을 대조한다. Lino는 모델 목록을 받기 전에도 전송 동의를 확인한다. | [ChatGPT](../Providers/ChatGPT/Text/README.md) · [Lino](../Providers/Lino/README.md) |
| 선택형 텍스트 | Google Interactions와 Claude Messages는 필요한 쪽만 추가한다. 앱이 인증과 전송을 맡는다. | [전송 계약](../Providers/RemoteText/README.md) · [개발 예제](../Examples/RemoteTextExample/README.md) |
| Apple | OS와 SDK에 따라 텍스트, 입력 한도 확인, 사용량, 도구 제안을 구분한다. | [지원 버전](PACKAGING.md#지원-버전과-기능) |
| 로컬 모델 | 설치·실행을 분리한다. 모델 전환과 메모리 회수는 앱이 해제 권한을 준 모델만 대상으로 한다. | [MLX](../Providers/MLX/README.md) |
| 도구 | 기본 Skill 라우터는 승인한 실행기를 다시 확인한다. 관리형 세션은 저장된 도구 계약으로 미확정 결과를 조회한다. | [승인과 복구](../Agent/RunoPackage/docs/SPEC.md#승인-대상과-실행-결과) |
| 화면 | 제공자 목록, 설치 모델, 편집 중인 설정을 분리했다. 새 대화는 모델 선택을, 이어 쓰기는 기록 버전을 확인한다. | [채팅 UI](../UI/Chat/README.md) |
| 대화 | 일반·캐릭터 설정은 대화 시작 당시 값으로 유지한다. 일반 대화에 장면을 전달하면 실행 전에 중단한다. | [대화 조립](../Agent/RunoPackage/Sources/RunoManager/ManagedAgentAssembler.swift) |
| 인물 | 선택형 RunoPersona가 행동과 반응을 계산한다. 관계와 공동 경험을 분리하고 제안·저장·승인을 구분한다. | [반응 규칙](../Agent/RunoPersona/Sources/RunoPersona/PersonaReaction.swift) |
| 저장 | 장기 기억을 끄거나 고정 메모, 승인된 검색 저장소 하나를 선택한다. 사용자 발화 검색에는 선택형 RunoMemory를 사용한다. | [공개 API](API.md) |

개인 지식 질문은 [FolioReadingAgent](../Knowledge/FolioReadingAgent/README.md)가 기본이다. iPhone 15에서 [Runo 앱](../Apps/Runo/RunoApp.swift)을 별도 실행 인수 없이 열어 자료함에 합성 노트를 저장했다. 재실행 후 일반 입력창에서 Folio가 찾은 구절을 확인하고 기존 ChatGPT 연결로 한 번 질문했다. 13시 불가, 15시 가능, 14시부터 입장이라는 응답과 직접 인용의 바이트 일치, 원문 열기를 확인했다. 별도 확인 화면을 제거한 뒤 복원 직후 응답 표시가 누락되는 문제를 수정했다. [현재 입력창](../Qualification/RunoConsumer/README.md)에서 같은 질문으로 화살표 한 번부터 원문 열기까지 확인했다. 텍스트 첨부 추가와 삭제도 기기에서 확인했다. 첨부 자체를 모델에 전송하지는 않았다. 독립 앱의 직접 로그인은 미검증이다. 독립 Lino와 자료함 조회 도구는 선택 사항이다. [FolioAgentTools](../Knowledge/FolioAgentTools/README.md)는 FolioCore 0.8.0의 원문 검색·지식 검색·근거 읽기·관계 조회를 승인 도구로 연결한다. 앱이 접근 권한을 관리한다. 자동 동기화나 쓰기는 포함하지 않는다. Git 루트의 외부 라이브러리 버전 제약은 여러 제품이 공유한다. [필요한 패키지만 조립하는 방법](PACKAGING.md#minimal-model-and-ui-graphs)을 참고한다.

[구현 검토](production/IMPLEMENTATION_REVIEW.md) · [남은 출시 조건](production/QUALIFICATION.md) · [후속 작업](PLAN.md)

## 프로젝트·상세 분석 색인

| material unit | 상세 정본 |
|---|---|
| LanguageModelCore | [ANALYSIS](../Model/LanguageModelCore/ANALYSIS.md) |
| LanguageModelRuntime·대화 façade | [ANALYSIS](../Model/LanguageModelRuntime/ANALYSIS.md) |
| ModelHub | [ANALYSIS](../Model/ModelHub/ANALYSIS.md) |
| ModelArtifactStore | [ANALYSIS](../Model/ModelArtifactStore/ANALYSIS.md) |
| Apple 모델 adapter 경계 | [ANALYSIS](../Model/FoundationModelsBridge/ANALYSIS.md) |
| MLX·LiteRT·LEAP native provider | [ANALYSIS](../Providers/ANALYSIS.md) |
| ChatGPT Account·Text·Image | [ANALYSIS](../Providers/ChatGPT/ANALYSIS.md) |
| Runo 실행 시스템 | [ANALYSIS](../Agent/RunoPackage/ANALYSIS.md) |
| ChatGPT Agent 조립·이미지 capability | [ANALYSIS](../Agent/RunoPackage/Packages/ChatGPTImageCapability/ANALYSIS.md) |
| RunoMCP | [ANALYSIS](../Agent/RunoPackage/Packages/RunoMCP/ANALYSIS.md) |
| ASK 지식 실행 시스템 | [ANALYSIS](../Knowledge/ASK/ANALYSIS.md) |
| ASKAgentTools | [ANALYSIS](../Knowledge/ASK/Packages/ASKAgentTools/ANALYSIS.md) |
| ASKTutor | [ANALYSIS](../Knowledge/ASK/Packages/ASKTutor/ANALYSIS.md) |
| UI 프레젠테이션 | [ANALYSIS](../UI/ANALYSIS.md) |
| Qualification·검증 도구·외부 경계 | [ANALYSIS](../Qualification/ANALYSIS.md) |

각 ANALYSIS가 caller/handler/input/state/effect/output·실제 경로·findings를 소유한다. 독립 제품 정체성은 [Runo](../Agent/RunoPackage/docs/IDENTITY_AND_EVOLUTION.md), [ASK](../Knowledge/ASK/docs/IDENTITY_AND_EVOLUTION.md), [ASKTutor](../Knowledge/ASK/Packages/ASKTutor/docs/IDENTITY_AND_EVOLUTION.md)가 소유한다. root는 이를 단일 제품으로 합치지 않는다.
