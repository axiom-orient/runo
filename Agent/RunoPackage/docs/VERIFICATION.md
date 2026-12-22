# Runo Verification

현재 실행 범위와 한계는 [출시 판단](../../../docs/production/QUALIFICATION.md)에서 관리한다.

## 다른 Mac에서 작업하기

개발은 원격 main에서 이어간다. 루트 SwiftPM의 [지원 환경](../../../docs/PACKAGING.md#지원-버전과-기능)을 먼저 확인한다. 기존 실행 기록과 개발 서명은 컴퓨터 사이에 동기화하지 않는다.

검사 도구가 iOS 시뮬레이터를 사용할 때만 로컬에서 허용한 기존 iOS 26.5 iPhone 17 Pro Max의 UDID를 환경 변수 `RUNO_IOS_SIMULATOR_UDID`에 설정한다. 값이 없으면 기기를 선택하지 않는다. `NATIVEAI_IOS_DESTINATION`을 함께 쓰면 같은 대상을 지정해야 한다. 일반 SDK 개발에는 이 설정이 필요하지 않다.

## Runo 실행과 외부 연동 분리

저장소 루트에서 아래 명령으로 제어된 모델 응답을 사용하는 14개 테스트 타깃을 실행한다. 실행 루프, 승인, 저장과 복구, 관리자, 스킬, 메모리, 목표, 합의 및 런타임 계약을 포함한다. 모든 타깃에서 실행 종료를 확인한다. 실패, 누락, 건너뛴 사례는 통과로 세지 않는다.

```sh
swift test --package-path Agent/RunoPackage --filter 'RunoTests|RunoDomainTests|RunoExecutionTests|RunoStoreTests|RunoManagerTests|RunoSkillsTests|RunoGoalsTests|RunoConsensusTests|RunoEvolutionTests|RunoEvolutionSkillsTests|RunoMemoryTests|RunoMemoryProjectionTests|RunoTestSupportTests|LanguageModelRuntimeTests'
```

모델 응답이 틀려도 잘못된 도구 호출을 거절하고 정정된 호출만 실행해야 한다. 이 동작과 취소, 승인, 중복 실행 방지는 Runo의 책임이다. 모델이 정정 응답을 스스로 생성하는지는 실제 공급자별로 검증한다.

웹·브라우저·HTML·OS 도구는 전체 패키지 실행에서 함께 확인한다. 어댑터 실패 원인은 재현 결과로 판단한다. WebKit 프로세스 종료만으로 OS나 모델의 책임을 확정하지 않는다. 계정과 모델의 실응답, 원격 소비, 기기 결과도 독립적으로 기록한다.

## macOS 웹과 계정 콜백

로그인한 Mac의 터미널에서 저장소 루트로 이동한 뒤 실행한다. Xcode를 설치한 경로가 다르면 `DEVELOPER_DIR`을 맞춘다. 계정과 토큰은 필요 없다. 다른 로그인이나 같은 포트를 쓰는 검사가 끝난 다음 실행한다.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 tools/verify-macos-native.py
```

[검사기](../../../tools/verify-macos-native.py)는 임시 디렉터리 위치를 출력하고 그 안에 개별 로그와 `results.json`을 남긴다. 빌드 결과만 재사용하려면 별도 경로를 `--scratch`로 지정한다. `--output`에는 아직 없는 증거 디렉터리를 지정한다.

| 대조 결과 | 다음 조치 |
| --- | --- |
| WebKit 대조 실패 | [독립 프로그램](../../../tools/macos-webkit-control.swift)이 비영구 저장소에서 로컬 HTML과 JavaScript를 실행한다. `control.log`의 프로세스 종료와 권한 거부를 확인한다. 호스트의 WebKit 실행이 가능한 macOS 세션에서 다시 확인한다. |
| 루프백 대조 실패 | Python이 IPv4 루프백의 임시 포트를 열고 한 바이트를 주고받을 수 있는지 확인한다. `EPERM` 또는 `EACCES`이면 해당 프로세스의 실행 정책을 점검한다. |
| 대조 성공, 제품 실패 | `agent.log`와 `account.log`에서 실패한 호출을 조사한다. 임시 포트 성공만으로 등록 포트의 가용성을 판정할 수 없다. |
| 모두 통과 | 해당 Mac에서의 웹 동작과 실제 루프백 수신만 확인된다. 실제 계정 로그인, 기기 권한, 모델 품질은 별도 항목이다. |

검사 중 소스가 바뀌거나 필수 시험이 누락되면 통과하지 않는다. iOS에서 제외되는 웹 스킬 시험이 있어 시뮬레이터 결과는 이 검사를 대신할 수 없다. 앱 샌드박스의 수신 권한은 [계정 호스트 설정](../../../Providers/ChatGPT/Account/README.md#macos-콜백-권한)을 따른다.

### 검증 결과의 판정 순서

[실행기](../../../tools/verify-macos-native.py)는 호스트 정보, 대조 결과, 패키지별 명령과 종료 코드를 수집한다. [판정 함수](../../../tools/native_gate.py)는 다음 순서로 평가한다.

1. 소스가 바뀌면 `SOURCE_CHANGED`로 처리하고 같은 소스에서 다시 실행한다.
2. WebKit 대조 실행 파일의 빌드나 시작에 실패하면 대조는 `NOT_RUN`, 웹 검사군은 `SUITE_FAILED`다. `compile.log` 또는 `control.log`를 확인한다.
3. 실제 시작한 웹 콘텐츠 또는 계정 소켓 대조가 실패하면 해당 검사군만 `BLOCKED_HOST`로 기록한다. 제품의 실패 기록도 보존한다.
4. 대조가 성공해도 정의 누락, 건너뜀, 중복, 다른 시험의 대체 실행, 비정상 종료가 있으면 `SUITE_FAILED`로 기록한다.
5. `interruptions.log`에서 탐색·스냅샷·JavaScript·웹 스킬의 중단 시험 8개를 따로 판정한다. 콘텐츠 프로세스가 시작되지 않아도 이 시험의 실패를 호스트 탓으로 분류하지 않는다.
6. 세 검사군 모두 필수 시험이 각각 한 번 성공하고 두 대조가 통과해야 명령이 0으로 끝난다.

[수동 워크플로](../../../.github/workflows/macos-native.yml)는 기본 브랜치에 반영된 뒤 GitHub Actions에서 실행한다. `macos-26`에서 계정 없이 검사하고 실패해도 로그를 7일간 보관한다. 실행한 커밋과 로컬 소스 해시가 다르면 현행 증거로 쓰지 않는다. 배포 단계는 없다.

## 추가 검사

```sh
python3 tools/verify-portable.py
python3 tools/verify-native-kernel.py
python3 tools/check-boundaries.py
```

전체 package test는 NaturalLanguage 등 Apple framework가 제공되는 환경에서
`swift test --package-path Agent/RunoPackage`로 별도 실행한다.
실제 consumer의 범위/receipt는 [QUALIFICATION](QUALIFICATION.md)을 따른다.
