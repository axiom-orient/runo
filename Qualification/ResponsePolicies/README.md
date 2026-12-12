# 실제 응답·내구성 검증

`ResponsePolicyQualification`은 기존 다국어·캐릭터 응답 관찰 도구다. `DurableLiveQualification`은 실제 FoundationModels를 사용하는 AgentManager의 생성·중단·재열기를 검증한다. macOS 26 이상과 사용 가능한 Apple Intelligence가 필요하며 실계정 자격증명을 읽지 않는다.

저장소 root에서 아래 명령을 실행한다. supervisor의 작업 디렉터리는 `Agent`이며, scratch와 evidence는 저장소 밖의 새 경로여야 한다.

```sh
python3 Agent/scripts/verify_local.py --evidence $TMPDIR/native-proof --label build --timeout 180 -- \
  swift build --package-path Qualification/ResponsePolicies \
  --scratch-path $TMPDIR/native-proof/build --product DurableLiveQualification --jobs 4 -Xswiftc -warnings-as-errors
python3 Agent/scripts/verify_local.py --evidence $TMPDIR/native-proof --label lifecycle --timeout 180 -- \
  env RUNO_LIVE_FOUNDATION=1 python3 Qualification/ResponsePolicies/check_durable_lifecycle.py \
  $TMPDIR/native-proof/build/debug/DurableLiveQualification $TMPDIR/native-proof/new-data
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

승인 대기와 재실행, Apple 도구 인계의 현재 상태는 [출시 판단](../../docs/production/QUALIFICATION.md)을 따른다.
