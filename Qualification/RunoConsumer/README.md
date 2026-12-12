# 공통 UI를 가져다 쓰는 검증 껍데기

이 앱은 제품이 아니다. Root `Runo`의 `RunoUIIntegration` product를 직접 가져와 `RunoView(controller:)` 하나를 넣는 검증용 host다. 채팅·기록·설정·온보딩·계정 UI는 모두 라이브러리에 있다. 기본 실행은 샘플 문서·문서 도구 없이 범용 채팅으로 시작한다.

host는 scene, 앱의 데이터/credential namespace와 실제 Account를 조립한다. 정상 아이콘 실행은 마지막 live namespace를 유지한다. 개발 서명은 gitignored `Developer.local.xcconfig`의 기존 team과 profile을 사용하며 SDK 의존성이 아니다. 배포·CI/CD·App Store 제출을 구성하지 않는다.

검증 옵션은 다음과 같고 SDK에 포함되지 않는다.

- `--controlled-ui`: 제어된 모델 출력으로 UI/Manager/SQLite 연결을 검사한다. 실제 inference가 아님을 화면에 표시한다.
- `--settings-only`: 외부 NavigationStack 없이 공통 설정 View를 직접 붙이는 진입을 검사한다.
- `--skill-editor-ui`: 제어된 UI의 독립 namespace에 파일 편집 검증용 패키지를 가져온다. 기본 화면·실계정에는 추가하지 않는다.
- `--unavailable-ui`: 준비 불가 UI. 인증 상태를 가짜 성공으로 만들지 않는다.
- `--document-ui`: 별도 승인/effect fixture만 추가한다. 기본 화면에는 문서가 없다.
- `--test-run <UUID>`: 테스트별 namespace. 제어된 namespace는 실제 계정 namespace를 바꾸지 않는다.
- `--chat-verification`: 같은 공개 Controller로 실제 2회 대화와 동일 세션 유지를 검사한다. UI를 대체하거나 모델 응답을 만들어내지 않는다.

`report.json`은 실제 owner의 상태·PID·session/model·메시지 수를 기록한다. credential/OAuth URL/state/code/token·계정 식별자는 기록하지 않는다. 기본 실행은 공통 `.onDevice(...)` 조립의 Apple·QAD·MLX·LiteRT와 선택형 실제 ChatGPT provider를 사용한다. 현재 상태는 [실행 범위](../../docs/production/QUALIFICATION.md)에서 확인한다.

`testLFM3QADRealTwoTurnChat`은 테스트 러너 환경의 `RUNO_QAD_DEVICE_LIVE=1`을 명시한 물리 기기 실행만 허용한다. 기본 실행은 skip이며 자동 모델 다운로드·로그인을 하지 않는다. 이전 QAD 기기 기록은 [현재 소스의 통과 근거](../../docs/production/QUALIFICATION.md)로 사용하지 않는다.

`--selection-one-shot --test-run selection-preserve-<UUID>`는 아이폰의 선택 복원·전환 금지와 실제 Lino 응답 1회를 분리해 확인한다. 대체 provider는 준비 상태만 제공하며 응답을 생성하지 않는다. 요청 전 marker를 저장해 재실행은 복원만 검사한다. `--selection-cleanup`은 지정한 검증 namespace를 지운 뒤 원래 namespace로 돌아간다. 일반 실행·계정 선택에는 적용하지 않는다.
