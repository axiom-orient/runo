# Runo 구현 검토

## 2026-12-21 · 소비자의 성공 판정

실제 승인으로 만들어진 SQLite를 공개 Agent로 조회하자 다른 호출 ID가 같은 영수증을 돌려줬다. 직접 실행과 재시작 복구가 [같은 조회 함수](../../Agent/RunoPackage/Sources/RunoExecution/Tools/ToolEffectLedger.swift)를 사용하도록 고쳤다. 공백만 있는 값은 거부한다. 저장소가 반환한 세션·범위·키도 확인한다. [SQLite 저장](../../Agent/RunoPackage/Sources/RunoStore/SQLite/StoreSQLiteConnection.swift)은 문자열의 UTF-8 바이트 길이를 보존한다. 예전 저장 키와 영수증 본문이 불일치하면 조회와 추가 쓰기를 중단한다. [SQLite 바인딩 명세](https://www.sqlite.org/c3ref/bind_blob.html)

독립 리뷰에서 채팅 검증이 응답 시간 초과를 무시하고 이전 답변을 새 구독 응답으로 셀 수 있음을 확인했다. [소비 앱](../../Qualification/RunoConsumer/App/ConsumerHost.swift)은 요청한 제공자와 새 코드로 한 번만 전송한다. [대화 판정](../../Qualification/RunoConsumer/App/ChatObservation.swift)은 별도 저장소 조회, 최초 시스템 지침, 변경되지 않은 이전 메시지와 실제 추가된 턴을 확인한다. 검증한 스냅샷의 응답 ID를 영수증에 쓴 뒤 화면에 완료를 표시한다. 답 불일치만으로 원인을 공급자에 귀속하지 않는다.

메모 소비 예제의 충돌에서 발견한 임시 파일을 정리했다. 기존 파일과 결과 미확정 쓰기를 보존한다. Python 최적화에서도 실제 모델 검증기의 자식 종료 대기와 원장 대조가 실행되도록 고쳤다. 대조 결과와 실기기 미실행 범위는 [출시 판단](QUALIFICATION.md)에 기록했다.
## 2026-12-20 · 브라우저 요청별 종료

수정 전에는 취소된 작업에서도 탐색 제출 함수가 실행됐다. 제출 함수가 nil을 반환하자 취소가 탐색 실패로 바뀌었다. [Swift의 취소 처리](https://developer.apple.com/documentation/swift/withtaskcancellationhandler(operation:oncancel:isolation:))와 [WKNavigation의 요청 식별](https://developer.apple.com/documentation/webkit/wknavigation)을 기준으로 다음 단위를 분리했다.

| 단위 | 판단 기준 | 검증할 반례 |
| --- | --- | --- |
| [탐색 대기](../../Agent/RunoPackage/Sources/RunoBrowser/BrowserNavigationWait.swift) | 요청마다 별도 객체가 대기와 타이머를 소유한다. 첫 종료에서 참조를 지운다. | 완료된 A의 취소와 시간 초과가 같은 뷰의 B를 중지하지 않는다. |
| [탐색 위임](../../Agent/RunoPackage/Sources/RunoBrowser/BrowserNavigationDelegate.swift) | 완료·실패 통지는 현재 WKNavigation과 동일해야 한다. | nil 또는 이전 요청의 완료 통지로 새 탐색을 확정하지 않는다. |
| [스크립트](../../Agent/RunoPackage/Sources/RunoBrowser/BrowserJavaScriptRunner.swift) | 접수된 호출 ID의 첫 결과만 처리한다. 대기를 비운 뒤 중단을 알린다. | 중복 취소와 순서가 뒤바뀐 프로세스 종료 통지는 교체를 한 번만 요청한다. 제출 전 취소와 값 변환 오류는 제외한다. |
| [세션](../../Agent/RunoPackage/Sources/RunoBrowser/BrowserSession.swift) | 세션이 교체 여부를 소유한다. 공개 중지 요청은 각 대기를 닫고 WebKit을 중지한다. | 중지 중에 스크립트 취소가 다시 중지를 요청해도 중첩 호출을 막는다. |
| [스냅샷](../../Agent/RunoPackage/Sources/RunoBrowser/BrowserSnapshotRunner.swift) | 취소를 확인한 뒤 촬영을 요청한다. 완료는 원래 요청 ID에만 전달한다. | 취소된 촬영은 제출하지 않고 이전 이미지로 다음 촬영을 완료하지 않는다. |

[중단 시험](../../Agent/RunoPackage/Tests/RunoBrowserTests/BrowserInterruptionTests.swift)은 콜백의 순서를 제어한다. [실제 페이지 시험](../../Agent/RunoPackage/Tests/RunoBrowserTests/BrowserWebKitTests.swift)은 시간 초과와 교체 오류의 종류까지 검사한다. [WebKit 중지](https://developer.apple.com/documentation/webkit/wkwebview/stoploading())만으로 이미 제출한 동작이 취소됐다고 판정하지 않는다.

## 2026-12-20 · 웹 스킬의 종료 경계

[Swift 작업 그룹](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0304-structured-concurrency.md)은 자식 작업의 종료를 기다린다. [WebKit 비동기 호출](https://developer.apple.com/documentation/webkit/wkwebview/callasyncjavascript(_:arguments:in:in:completionhandler:))은 Promise의 결과를 기다릴 수 있다. 탐색 중지만으로 스크립트 응답을 보장할 수 없다.

| 단계와 책임 | 유지할 조건 | 실패 처리 |
| --- | --- | --- |
| [실행](../../Agent/RunoPackage/Sources/RunoSkillsWeb/Execution/WebKitExecutor.swift) | 실행마다 새 웹뷰를 쓴다. 탐색과 호출에 하나의 제한 시간을 적용한다. | 대기를 해제하고 자식 작업의 종료를 기다린다. 시간 초과 후 자동 재실행하지 않는다. |
| [탐색](../../Agent/RunoPackage/Sources/RunoSkillsWeb/Execution/WebKitNavigationBox.swift) | 문서 로드, 정책 확인, 진입점 확인, 호출 순서를 지킨다. | 정책 위반과 프로세스 종료는 진행 중인 대기를 실패시킨다. |
| [스크립트 대기](../../Agent/RunoPackage/Sources/RunoSkillsWeb/Execution/WebKitScriptEvaluation.swift) | 현재 호출 ID만 결과를 받는다. 메인 액터에서 대기 상태를 먼저 비운다. | 늦거나 중복된 응답을 버린다. Swift 대기 해제는 네이티브 실행 종료 증거가 아니다. |
| [회귀 시험](../../Agent/RunoPackage/Tests/RunoSkillsWebTests/SkillsWebKitTests.swift) | 대기 등록과 실제 JavaScript 진입을 구분한다. | Promise 안에서 보낸 메시지를 받기 전에는 시간 초과만으로 통과하지 않는다. |
| [계정 시험](../../Providers/ChatGPT/Account/Tests/ChatGPTAccountTests/LocalhostCallbackServerTests.swift) | 시작 전 취소와 콜백 대기 취소는 각각 CancellationError여야 한다. | 다른 오류는 실패다. 시작 중에는 준비 완료가 취소보다 앞설 수 있다. 두 경우 모두 종료 확인 후 같은 포트를 다시 쓸 수 있어야 한다. |

## 2026-12-20 · 실행 결과 전달

| 경계 | 확인한 문제 | 수정과 근거 |
| --- | --- | --- |
| 스킬 → 도구 | 잘못된 스크립트 이름을 기본 파일로 해석하거나 취소된 동작을 호출할 수 있었다. | [인자 검증](../../Agent/RunoPackage/Sources/RunoSkills/Models/SkillToolCallArguments.swift)과 호출 직전 취소 검사를 적용했다. |
| 도구 → Apple | 본문만 전달해 다음 위치와 오류 여부가 사라졌다. | [Apple 도구 이력](../../Providers/AppleSystemModel/Sources/AppleSystemModelProvider/FoundationModelsClient+Tools.swift)에서 공통 결과 변환을 사용한다. 기존 호출 ID와 도구 역할을 유지한다. |
| 저장 기록 → 채팅 | 형식이 맞는 해시와 일부 필드만으로 읽기 성공을 표시할 수 있었다. | [페이지 계산과 검증](../../Agent/RunoPackage/Sources/RunoSkills/Runtime/SkillSupportingFileRead.swift)이 같은 범위 규칙을 사용한다. |

[통합 시험](../../Agent/RunoPackage/Tests/RunoSkillsTests/SkillAgentIntegrationTests.swift)은 모델에 전달할 결과에서 다음 위치를 읽어 한글과 이모지가 섞인 파일을 복원한다. 실제 모델의 도구 선택 품질은 [출시 판단](QUALIFICATION.md)에서 별도로 관리한다.

## SwiftPM 0.2.3

[공동 이력](../../Agent/RunoPersona/README.md#관계와-회상)을 회상 한 건과 분리했다. 같은 주제만 회상하는 경우나 이전 장소에서 다시 만난 경우에는 회상 한 건으로 두 사람의 최근 활동을 판단할 수 없다. 앱은 허용된 이력에서 주제와 최근 시각을 읽고 자체 기준으로 관계 변화를 결정한다.

## SwiftPM 0.2.2

[발화 출처와 분기](../../Agent/RunoPackage/docs/SPEC.md#발화-출처와-분기)를 실행 계층에서 검증한다. 분기 전에 입력한 발화는 원래 대화에서만 기억으로 선택할 수 있다.

## SwiftPM 0.2.1

새 모델을 추가해도 기존 앱의 인증이나 기본 경로가 바뀌지 않도록 했다. 두 [텍스트 제공자](../../Providers/RemoteText/README.md)는 요청과 응답만 변환한다. 실행과 대화 기록은 기존 Runtime과 Session이 맡는다. 한쪽만 선택하거나 둘 다 제외할 수 있다. [예제](../../Examples/RemoteTextExample/README.md)는 별도 실행 패키지로 분리했다.

| 경계 | 확인한 문제 | 반영한 변경 |
| --- | --- | --- |
| [응답과 다음 대화](../../Model/LanguageModelCore/README.md) | 한 응답에서 너무 많은 조각을 허용하면 다음 요청에 담을 수 없었다. | 입력과 출력의 조각 수를 맞추고, 텍스트가 UTF-8 바이트까지 같은지 확인한다. 스트림은 프레임과 조각 한도를 모두 지킨다. |
| [ChatGPT 계정과 출력](../../Providers/ChatGPT/Text/README.md) | 전송 중 로그아웃하거나 마지막 응답이 앞선 조각과 충돌해도 대화나 도구 제안으로 남을 수 있었다. | 모델과 계정이 유효한지 확인하고 전송이 끝나야 완료를 알린다. 중단·거절된 응답에서는 도구를 제안하지 않는다. 모델 목록 캐시에는 인증 토큰을 두지 않는다. |
| [저장된 대화와 새 실행기](../../Agent/RunoPackage/docs/SPEC.md#계정별-저장과-전송) | 대화를 다시 열면 모델 이름이 같아도 다른 계정에 연결될 수 있었다. | 로그인별 UUID를 로컬에서 대조한다. 같은 로그인에서 토큰을 갱신해도 대화를 이어 갈 수 있다. |
| [Lino와 서버](../../Providers/Lino/README.md) | 동의 전에 목록을 조회할 수 있었고, 철회 전의 조회 결과가 뒤늦게 도착했다. 응답 크기는 전부 받은 뒤에 검사했다. | 같은 파일을 사용하는 다른 화면에서 동의를 철회하면 기존 실행기로 전송하지 않는다. 같은 동의가 유지되는 동안만 결과를 반영한다. 수신 중 크기를 제한하고 취소한 전송의 종료를 확인한다. 서버가 보낸 오류 문구는 그대로 저장하지 않는다. |

GitHub에서 스킬 목록을 찾을 때 [실제 요청 경로](../../Agent/RunoPackage/Sources/RunoSkills/Remote/URLSessionRemoteSkillFetcher+GitHubPlugins.swift)와 [저장소 예제](../../Agent/RunoPackage/Tests/RunoSkillsTests/GitHubRemoteSkillTests.swift)가 달라 404가 발생했다. 파일명은 `runo-skill-repository.json`으로 통일했고 본문의 `schemaVersion`은 그대로 유지했다.

[실행 범위와 남은 조건](QUALIFICATION.md)

## 2026-12-12 · SwiftPM 0.2.0

[캐릭터 대화 검토](../CHARACTER_AGENTS.md)에서 지속적인 말투, 현재 장면, 공동 경험과 실제 행동을 분리했다. 장면을 제공자에게 전달할 때 원본 식별값을 제외하며 복구에도 같은 변환을 적용한다. [지침 해석기](../../Agent/RunoPackage/Sources/RunoExecution/Instructions/PromptInstructionDocumentParser.swift)는 템플릿의 `runo-merge` 키만 읽는다. 인식하지 못한 값은 상위 지침을 유지하는 `append`로 처리한다.

[패키지](../../Package.swift)와 호출 경로를 읽고 수정했다. 실행 결과는 [출시 판단](QUALIFICATION.md)에서 분리해 관리한다.

| 경계 | 기존 위험 | 현재 처리 |
| --- | --- | --- |
| 모델 ↔ 앱 | 모든 모델과 계정 모듈이 공통 채팅에 필요했다. | [채팅 패키지](../../UI/Chat/Package.swift)는 제공자 계약을 사용한다. [기본 조립](../../UI/Integration/Sources/RunoUIIntegration/OnDevice.swift)만 구체 제공자와 계정을 등록한다. |
| 모델 ↔ 운영체제 | Apple 모델의 지원 버전이 설치형 모델의 진입점까지 제한했다. | 기기별 사용 가능 여부와 [OS·SDK 버전](../PACKAGING.md#지원-버전과-기능)을 나눴다. 텍스트와 도구 입력을 한 번씩 변환하고, 생성 종료 후에만 응답을 확정한다. |
| 화면 ↔ 대화 | 다른 창의 변경이나 늦은 조회가 초안의 전송 위치를 바꿀 수 있었다. | [컨트롤러](../../UI/Chat/Sources/RunoChatUI/AgentUIController.swift)는 대화·승인·복구를 한 기록으로 읽는다. [AgentManager](../../Agent/RunoPackage/Sources/RunoManager/AgentManager.swift)가 모델 선택과 대화 버전을 대조한다. |
| 모델 목록 ↔ 선택 | 제공자 하나의 오류가 전체 목록을 가리거나 다른 모델을 준비된 것으로 표시할 수 있었다. | [모델 목록](../../UI/Chat/Sources/RunoChatUI/AgentUIModelCatalog.swift)은 제공자별 결과를 보관한다. 현재 상태는 선택한 모델 ID로 계산한다. |
| 설정 ↔ 파일 | 원본 확인과 저장 사이에 다른 창이 같은 파일을 변경할 수 있었다. | [설정 초안](../../UI/Chat/Sources/RunoChatUI/AgentUISettings.swift)이 마지막 확인값을 전달한다. [작업 공간](../../Agent/RunoPackage/Sources/RunoManager/AgentWorkspace.swift)은 파일별로 잠금 안에서 원본 비교·저장·재조회를 수행한다. |
| 승인 ↔ 실행 | 같은 이름의 다른 실행기가 기존 승인을 사용할 수 있었다. | 기본 [Skill 라우터](../../Agent/RunoPackage/Sources/RunoSkills/HostBridge/SkillIntentRouterService.swift)는 실행기와 동작 정의를 고정한다. 외부 구현은 [승인 계약](../../Agent/RunoPackage/docs/SPEC.md#승인-대상과-실행-결과)을 따른다. |
| 도구 제거 ↔ 복구 | 현재 등록된 도구가 사라지면 미확정 결과를 확인하기 어려웠다. | [관리형 복구](../../Agent/RunoPackage/Sources/RunoManager/ManagedAgentAssembler.swift)는 실행 당시 계약을 읽는다. 결과 확정은 재실행 권한을 주지 않는다. |
| 서버 ↔ 로컬 | 서버 동의를 앱이나 대화의 다른 상태와 섞을 수 있었다. | [LinoProvider](../../Providers/Lino/README.md)는 수신처·동의·카탈로그를 확인한다. 독립 Lino의 자동 라우터는 사용하지 않는다. |
| 대화 방식 ↔ 기억 | 캐릭터 프로필 유무와 기억 사용 여부를 한 설정으로 취급하면 일반 업무에서 기억을 쓰기 어렵다. | [응답 설정](../../Agent/RunoPackage/Sources/RunoManager/Response/AgentResponseConfiguration.swift)으로 모드를 판정하고 장기 기억 소유권을 별도로 선택한다. 호스트가 선택한 인물의 반응은 독립 제품 [RunoPersona](../../Agent/RunoPersona/README.md)에서 구한다. |
| 일반 대화 ↔ 캐릭터 | 공통 언어 지침과 기본 Soul에 역할 연기 지시가 섞였다. | 프로필이 있을 때만 [캐릭터 지침](../../Agent/RunoPackage/Sources/RunoManager/ResponsePolicies/character.md)을 읽는다. 공통 지침에서 호스트 운영체제를 단정하지 않는다. |
| 후속 실행 ↔ 결과 확인 | 과거 지침을 재현하거나 현재 도구를 다시 조립해야 이전 작업을 확인할 수 있었다. | [조립 단계](../../Agent/RunoPackage/Sources/RunoManager/ManagedAgentAssembler.swift)가 현재 정책과 원래 실행 기록을 대조한다. 조회와 결과 확인은 원래 계약만 사용하며 실행기와 제공자를 준비하지 않는다. |
| 개인 지식 ↔ 대화 | 기본 검색 범위를 재사용하면 계정과 인물이 달라도 같은 기억을 읽을 수 있었다. | [관리형 범위](../../Agent/RunoPackage/Sources/RunoManager/ManagedKnowledge.swift)가 사용자·공간·Agent·모드에 묶인 한 출처만 허용한다. [RunoMemory](../../Agent/RunoPackage/Sources/RunoMemory/ToolPack/MemoryToolPack.swift)와 [Folio](../../Knowledge/FolioAgentTools/README.md)는 승인 후 기기 내 모델에서 조회한다. |

## 남은 한계

- Git 루트는 외부 의존성 버전 제약을 공유한다. 독립적인 로컬 의존성 구성이 필요하면 [소스 패키지](../PACKAGING.md#source-package-closures)를 선택한다.
- 설정 파일은 하나씩 반영한다. 여러 파일에 걸친 저장이 도중에 실패하면 먼저 확인된 파일은 유지하고 나머지 변경을 초안에 남긴다. 같은 잠금을 사용하지 않는 외부 프로그램의 쓰기까지 제어할 수는 없다.
- 외부 지식을 선택해도 Folio의 권한·동기화·도구가 자동으로 등록되지는 않는다. 소비 앱이 허용한 자료와 작업만 전달한다.
- 모바일 앱이 직접 관리하는 모델의 수명과 SDK가 관리하는 모델의 수명을 중복 지정하지 않는다. 앱별 자료함과 계정, 동기화 설정은 각 앱에서 관리한다.

## 이전 검토

2026-12-05에는 재진입 시 모델 선택 유지, 무료 모델 가격 해석, 서버 전송 코드와 배포 구성을 검토했다. 당시 iPhone 기록은 서버 응답 한 건과 선택 유지에 한정된다. 이후 변경한 소스의 실행 근거로 사용하지 않는다.
