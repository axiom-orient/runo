# 실제 응답·내구성 검증

`ResponsePolicyQualification`은 기존 다국어·캐릭터 응답 관찰 도구다. `DurableLiveQualification`은 실제 FoundationModels를 사용하는 AgentManager의 생성·중단·재열기를 검증한다. macOS 26 이상과 사용 가능한 Apple Intelligence가 필요하며 실계정 자격증명을 읽지 않는다.

저장소 루트에서 실행한다. 감독 프로세스는 `Agent/RunoPackage`에서 명령을 시작하므로 패키지와 관찰 프로그램에는 절대 경로를 전달한다.

```sh
repo=$(pwd)
proof=$(mktemp -d)
python3 Agent/RunoPackage/scripts/verify_local.py --evidence "$proof" --label build --timeout 600 -- \
  swift build --package-path "$repo/Qualification/ResponsePolicies" \
  --scratch-path "$proof/build" --product DurableLiveQualification --jobs 4 -Xswiftc -warnings-as-errors
python3 Agent/RunoPackage/scripts/verify_local.py --evidence "$proof" --label lifecycle --timeout 300 -- \
  env RUNO_LIVE_FOUNDATION=1 python3 "$repo/Qualification/ResponsePolicies/check_durable_lifecycle.py" \
  "$proof/build/debug/DurableLiveQualification" "$proof/new-data"
```

첫 프로세스가 실제 모델 응답을 저장한다. 두 번째 프로세스의 첫 실제 delta에서 테스트 observer가 정지 신호를 보내면 parent가 정확한 자식 handle을 SIGKILL하고 회수한다. 제3의 프로세스는 저장된 전체 메시지 prefix를 비교하고, running 세션의 재개가 같은 started 영수증을 복구 대기로 전환하는지 확인한다. 그 시점의 provider 시작 이벤트와 delta는 0이어야 한다. 이후 명시적 `.retry` 결정으로 실제 모델 호출을 완료한다. SDK에 crash hook을 추가하지 않는다.

`process-custody.json`, `interrupted-readback.json`, `expected.json`, `reopened.json`과 각 단계 로그가 실제 파일·영수증·프로세스 증거다. 데이터는 합성이며 검증 후에도 증거 경로에 남긴다. OS 모델 서비스 자체의 내부 작업, 전원 손실, 실제 기기나 cloud provider의 복구를 증명하지 않는다.

## OS 27 점검 초안과 도구 인계

`InspectionDraftQualification`은 정상 AgentManager 진입점으로 SOUL.md와 선택한 SKILL.md를 적용한다. 실제 Apple 모델이 load_skill 및 read_inspection_memo를 요청한다. 별도 프로세스에서 pending 승인을 확인·승인하고, Swift 도구 결과를 원래 ID로 모델에 돌려준다. 초안의 메모 식별자·표제, 승인 전 실행 0회, 승인 뒤 1회, 완료 재개와 중복 승인 차단, SQLite 승인/효과/결과 저널 순서를 검사한다. 합성 메모 파일과 로컬 실행 receipt만 사용하며 실제 메모 앱·외부 서비스는 호출하지 않는다.

`prepare`의 `run`은 `.deferToHost` 설정으로 저장된 승인 대기에서 반환한다. `restore`와 `approve`는 별도 프로세스에서 같은 승인 ID를 읽는다. `cancel`은 별도의 실제 추론 취소와 종료에 사용한다.

저장소 root를 실제 작업 디렉터리로 사용한다. evidence는 기존 경로를 덮어쓰지 않는 새 경로여야 한다.

```sh
swift build --package-path Qualification/ResponsePolicies --product InspectionDraftQualification
python3 Qualification/ResponsePolicies/check_inspection_draft.py \
  Qualification/ResponsePolicies/.build/debug/InspectionDraftQualification \
  /absolute/path/to/new-inspection-evidence
```

macOS 27과 사용 가능한 Apple Intelligence가 필요하다. 스크립트가 각 프로세스에 명시적인 live opt-in을 전달하며 실패 시 자동 재시도하지 않는다. caller의 `toolCallingMode`는 Agent 요청 기록으로 필수 호출 단계와 최종 텍스트 단계를 선택한다. 기본 automatic 모드가 임의 작업 절차의 준수를 보장하지는 않는다. 문자열 길이는 native regex로 강제하지 않고 원래 Agent schema validator가 실행 전에 검증한다.

### 이름을 말하지 않은 Skill 요청

기존 Apple Intelligence를 사용할 수 있는 macOS 27에서, 아래 명령은 기본 `.automatic` 모드에서 같은 한국어 요청을 두 개의 새 대화로 실행한다. 선택한 실제 Skill이 있는 경우와 같은 Skill을 선택하지 않은 경우를 비교한다. 두 경우 모두 관계없는 Skill 하나는 선택 상태다. 읽기 전용 도구만 열고, 매 시험 쌍에 새로 만든 합성 파일을 사용한다.

```sh
RUNO_LIVE_FOUNDATION=1 /absolute/path/to/InspectionDraftQualification discover /absolute/path/to/new-synthetic-root
```

선택한 경우에만 실제 모델이 보낸 `load_skill`과 `read_skill_file` 호출 ID를 재조회한 저장 결과와 대조한다. 숨겨진 참조값이 미리보기에는 없고 실제 파일 결과와 최종 메모에 들어간 것을 확인한다. 선택하지 않은 경우에는 해당 Skill의 성공 결과가 0개여야 한다. 완료하지 못하면 실패로 남기며 자동 재시도하지 않는다. 기본 모드의 특정 요청 한 쌍을 보는 검사이지, 모든 모델이나 요청의 자동 선택을 보증하지 않는다.

### 호스트가 첫 메시지에서 직접 지정한 Skill

```sh
RUNO_LIVE_FOUNDATION=1 /absolute/path/to/InspectionDraftQualification directed /absolute/path/to/new-synthetic-root
```

새 로컬 합성 스킬을 `AgentManager.skillForNextRun`과 첫 텍스트 `run(using:)`으로 지정한다. 기존 Apple Intelligence의 표준 automatic 요청을 그대로 전달하며 이 검증에서만 두 번째 실제 추론을 시작하지 않는다. 저장된 호스트 읽기 1건, 실제 첫 요청의 같은 결과와 갑작스런 재호출 부재, 스킬 본문에만 있는 검토 코드 응답, 새 저장소 핸들의 재조회 일치를 확인한다. 화면 클릭이나 모든 요청의 동작을 검증하는 명령은 아니다. 추가 도구 호출이나 출력 불일치는 재시도 없이 실패로 남긴다.

승인 대기와 재실행, Apple 도구 인계의 현재 상태는 [출시 판단](../../docs/production/QUALIFICATION.md)을 따른다.

### Apple Intelligence와 ChatGPT 구독의 지정 스킬 비교

두 경로 모두 새 점검 코드가 들어 있는 합성 스킬을 지정하고 같은 한국어 요청을 보낸다. 모델은 코드만 답해야 하며 다시 연 저장소의 도구 결과와 일치해야 한다. 첫 읽기는 호스트가 지정한다. 자율 탐색은 별도 검사다.

```sh
RUNO_LIVE_FOUNDATION=1 /absolute/path/to/InspectionDraftQualification directed /absolute/path/to/fresh-root
RUNO_LIVE_AUTH_FILE="$HOME/.codex/auth.json" RUNO_LIVE_SKILL_MODEL="$MODEL_ID"   swift test --package-path Qualification/ChatGPTCompositionChecks --filter subscriptionDirectedSkill
```

`MODEL_ID`에 계정이 제공하는 정확한 모델 ID를 지정한다. 인증 파일은 읽기 전용이며 이 경로는 토큰을 갱신하지 않는다. 구독 테스트는 실서비스에 합성 요청만 보낸다. 결과가 없거나 테스트가 건너뛰어졌다면 성공으로 집계하지 않는다.

## 실제 실행에서 남는 증거

`directed`는 저장된 선택 스킬의 호출과 결과를 첫 모델 요청과 대조한 뒤 `directed-handoff.json`을 기록한다. 이 파일은 Runo가 요청을 구성했다는 증거다. 모델이 응답하기 전에 오류가 나더라도 보존한다. 실제 답변과 재조회까지 확인한 경우에만 `directed-proof.json`을 만든다. 이전 작업의 미확정 상태를 지우거나 같은 작업을 자동 반복하지 않는다.

macOS에서 다음 명령으로 로컬 페이지를 연다. 출력 디렉터리는 새 경로여야 한다.

```sh
work=$(mktemp -d)
swift run --package-path Qualification/ResponsePolicies BrowserInteraction "$work/page"
```

[BrowserInteraction](Sources/BrowserInteraction/BrowserInteraction.swift)은 RunoBrowser의 공개 API로 입력란을 찾고 새 문자열을 입력한 뒤 Save를 누른다. 성공 시 `before.png`, `after.png`, `output.html`을 남긴다. 저장된 문단과 출력 문자열을 대조하고 두 이미지의 실제 화면 변화를 확인한다. `input.html`만 있으면 페이지 동작을 확인할 수 없다. 별도 [macOS 워크플로](../../.github/workflows/macos-native.yml)에서도 이 명령과 메모 예제를 각각 실행한다.

## 정상 macOS 앱 호스트 대조

[macOS WebKit 검사 프로젝트](macOSWebKitQualification.xcodeproj/project.pbxproj)는 기존 합성 입력을 일반 AppKit 수명 주기에서 실행한다. 제품 타깃이나 배포 앱이 아니다. `StockWebKitQualification`은 AppKit/WebKit만 사용한다. `RunoWebKitQualification`만 로컬 `RunoBrowser`에 연결한다. 실제 링크 대조 시 Stock의 구현 dylib 링크 입력에도 Runo 모듈이 없어야 한다. Xcode가 별도 debug dylib를 생성하는 구성에서는 실행 스텁의 link map만으로 판정하지 않는다. 같은 프로젝트가 로컬 패키지를 해석할 수 있으므로 선언상 링크 없음이 독립 빌드나 실제 링크의 증거는 아니다. 정상 Xcode에서 Stock을 실제로 빌드·실행했다. 첫 시도는 Xcode가 붙인 인수에서 멈췄고, [승인된 두 번째 시도](../../docs/production/QUALIFICATION.md#인수-수정본-순정-webkit-탐색-콜백-도달)는 실제 WebKit 탐색 완료 콜백에 도달했지만 네이티브 제목 대조가 실패해 DOM 검사 전에 멈췄다. [새 DOM 대조 실행](../../docs/production/QUALIFICATION.md#dom-직접-대조와-sdk-노트-실사용)에서는 Stock과 SDK가 각각 한 번 통과했다. 같은 Stock 기록으로 SDK의 실제 입력·저장·DOM 내보내기·화면 변화를 확인했다.

맥미니(macOS 27.0.1, arm64, Swift 6.4.4, macOS SDK 27.3)에서 소스와 모듈만 따로 확인했다.

- Stock: 설치된 Swift 드라이버가 공통 호스트와 Apple 단독 검사 소스를 `-typecheck -warnings-as-errors`로 검사했다. 종료 코드 0, 2초다. 프로젝트 선언과 Swift 문법 4개 구성도 통과했다.
- SDK: `swift build --target RunoWebKitSDKHostCompileCheck --disable-automatic-resolution --disable-dependency-cache`에서 원본과 바이트가 같은 호스트 소스 3개와 실제 로컬 패키지의 Swift 소스 74개를 컴파일했다. 임시 라이브러리 타깃의 모듈과 `RunoBrowser`, `RunoDomain`, `RunoWebKitRules`, `LanguageModelCore` 모듈 생성을 확인했다. 종료 코드 0, 빌드 11.47초다. 로컬 패키지 Swift 소스와 manifest의 입력 지문은 `bcb0ef707be73d9bebc84eb647991189f8cfa41ccf8f9bd1d88a9379cd7d8ada`다. 원본 입력과 기존 패키지 폴더의 검사 대상 메타데이터를 전후 대조했고 임시 작업 폴더는 제거했다.

최신 DOM 대조 소스도 순정 Swift 타입 검사와 실제 로컬 RunoBrowser를 연결한 임시 SDK 소비자 모듈의 컴파일을 통과했다. 동일한 판정 함수의 합성 입력 9개와 제목 분류 3개도 확인했다. 이 컴파일 검사는 위 실제 Xcode 대조와 별개다.

실행 권한이 있는 개발자가 **같은** Mac의 로컬 Xcode에서 My Mac, Debug 구성으로 시행한다. 검사용 프로젝트의 Debug만 활성 Mac 아키텍처를 빌드한다. 스킴에서 Universal을 강제하지 않는다. 여기에는 호스트 제한 변경·권한 우회·외부 게시·계정이나 모델 호출이 없다. 부팅 세션 값은 같은 실행 쌍을 대조하기 위해 작업 폴더의 로컬 기록에만 남긴다. 다른 사람이 편집하거나 복사한 기록은 인수 근거로 사용하지 않는다.

1. 승인된 작업 경로에 새 빈 디렉터리 하나를 만든다. 현재 사용자가 소유하고 권한은 `0700`이어야 한다. 두 타깃의 Xcode Run Arguments에 같은 절대 경로를 사용자 인수 하나로 지정한다. Xcode 자체가 덧붙인 `-ApplePersistenceIgnoreState YES`만 경로와 별도로 인식한다. 직접 추가할 인수가 아니다.
2. `StockWebKitQualification`부터 실행한다. `APPKIT_DID_FINISH_LAUNCHING` 이후 비영속 Apple `WKWebView`에서 요청한 합성 페이지의 탐색이 완료되고, 메인 프레임의 `about:blank`·DOM 제목 `Local`·고정 합성 마커·`2+2=4`를 모두 확인해야 `STOCK_PASS <run-id>`와 `stock.json`을 남긴다. `STOCK_PROJECTED_TITLE`은 네이티브 제목의 진단일 뿐 합격 기준이 아니다. 실패나 시간 초과 시 SDK를 실행하지 않는다.
3. 같은 경로로 15분 안에 `RunoWebKitQualification`을 한 번 실행한다. Stock 기록의 경로·장치와 파일 번호·현재 부팅 세션·사용자·macOS/WebKit 버전·합성 입력이 일치하지 않거나 부팅 세션을 읽지 못하면 `BrowserSession`을 만들기 전에 멈춘다. 기록은 고정한 디렉터리의 4KiB 이내 0600 일반 파일만 읽으며, 15분은 재부팅을 넘지 않는 단조 시간으로 계산한다. 그 기록으로 `sdk/`가 생기면 같은 폴더에서 다시 실행하지 않는다.
4. 동일 합성 페이지에서 같은 DOM 기준으로 `SDK_SMOKE_PASS`를 확인한 이후, 노트 페이지에서 입력란 실제 값·저장 전 0회와 저장 후 1회·문단과 내보낸 DOM의 같은 임의 문자열·디코딩한 픽셀 변화를 모두 확인해야 `SDK_INTERACTION_PASS`를 남긴다. `sdk/input.html`, `before.png`, `after.png`, `output.html`만으로 성공을 판정하지 않는다. 콘솔의 같은 run ID와 `PIXELS_CHANGED <변경 픽셀>/<전체 픽셀>`, 정상 종료를 함께 확인한다.

과거 CLI의 콘텐츠 프로세스 종료와 무창 앱의 수명 주기 전 차단은 [출시 판단](../../docs/production/QUALIFICATION.md#무창-appkit-호스트-시작-대조)에 구분했다. 이 앱에서도 수명 주기 전에 종료되면 호스트 시작 차단이다. Stock이 통과하고 SDK가 실패한 경우에만 해당 SDK 단계의 차이를 조사한다. 로컬 페이지 대조가 통과해도 전체 브라우저 복구, 모델, 로그인 콜백, 배포를 증명하지 않는다.
