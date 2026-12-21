# Runo 승인과 재실행 예제

Apple Silicon Mac에서 저장소 루트를 기준으로 실행한다. macOS 26 이상과 Swift 6.2 이상이 필요하다. 계정과 외부 모델은 사용하지 않는다.

```sh
swift run --package-path Examples/AgentExample AgentExample --approve
swift run --package-path Examples/AgentExample AgentExample --deny
```

각 명령은 새 임시 디렉터리를 만들고 종료 시 정리한다. 두 명령은 서로 다른 세션 저장소를 사용한다. 옵션을 생략하면 작업을 시작하지 않고 종료 코드 64를 반환한다.

| 단계 | 확인할 결과 |
| --- | --- |
| 도구 제안 | 승인을 기다리는 동안 파일 쓰기 0회 |
| 같은 저장소로 Agent 재생성 | 대기 중인 요청 ID와 도구 인자가 일치 |
| 승인 | 파일 내용이 Runo이고 쓰기 1회, 효과 원장 완료 |
| 거절 | 쓰기 0회, 파일 없음 |
| 다시 열고 같은 승인 제출 | 두 경로 모두 거부, 쓰기 횟수 유지 |

[실행 코드](Sources/AgentExample/main.swift)의 NoteModel이 정해진 도구 호출을 제안한다. 파일 쓰기, 승인, 세션 저장, 복구와 종료는 공개 API로 실행한다. 한 프로세스에서 Agent를 다시 생성하는 예제다. 프로세스 강제 종료나 실제 모델의 도구 선택은 별도 검증 대상이다.

소비 앱은 [매니페스트](Package.swift)처럼 Runo와 LanguageModelRuntime을 선택한다. 앱에서 만든 ModelRuntime은 앱에서 종료한다. 미확정 작업이 있으면 저장소를 보존하고 [복구 계약](../../docs/API.md#요청과-복구)을 따른다.

## 실제 파일과 프로세스 복구 관찰

다음 명령은 매 단계마다 새 프로세스를 실행한다. 메모 내용은 매번 다르다. 제안은 예제 모델이 만들고 승인과 도구 호출은 Runo가 처리한다. [외부 관찰 프로그램](../../tools/observe-agent.py)은 파일을 열고 SQLite를 읽기 전용으로 조회한다. 작업 디렉터리는 자동으로 지우지 않는다.

```sh
swift build --package-path Examples/AgentExample --product AgentExample
bin=$(swift build --package-path Examples/AgentExample --show-bin-path)
work=$(mktemp -d)
python3 tools/observe-agent.py "$bin/AgentExample" "$work/evidence"
```

- `prepare DIR TEXT`는 새 전용 디렉터리에 승인 요청을 저장한다. `inspect DIR`에서 요청 ID와 도구 이름, 메모 내용을 확인한다.
- `approve DIR REQUEST_ID` 또는 `deny DIR REQUEST_ID`로 결정한다. 세션 종료와 파일 생성 성공은 구분한다. 파일 생성에는 완료된 도구 기록이 필요하다. `processAttempts`는 현재 프로세스의 호출 수다.
- `approve-paused`는 파일을 만든 직후 표식을 출력하고 표준 입력 한 줄 또는 EOF까지 기다린다. 관찰 프로그램은 파이프를 유지하고 직접 실행한 자식 프로세스만 종료한다.
- `resume DIR`은 미확정 쓰기를 다시 실행할 수 없다. 호스트가 결과를 확인한 후 `confirm DIR CALL_ID`로 완료를 기록한다. 불일치하면 원장과 메모를 보존한다.
- 기존 `note.txt`와 충돌하면 원문을 보존한다. 해당 호출이 만든 임시 파일만 정리한다. 관찰 프로그램은 승인·거절·복구 시 호출 횟수와 최종 답변을 도구 결과 및 SQLite와 대조한다. 복구 확인을 반복해도 같은 메모의 내용·inode·수정 시각이 유지되어야 한다.

이 예제는 로컬 파일시스템의 하드링크를 사용한다. `.note-origin`과 `note.txt`는 같은 파일을 가리킨다. 둘을 독립 백업으로 사용하지 않는다. 복구할 때 장치 번호, inode와 승인 내용을 대조한다. 작업 디렉터리를 제어하는 다른 프로세스가 두 이름을 함께 조작할 수 있는 환경에는 이 방식을 적용하지 않는다. 전원 장애나 외부 결제 복구를 증명하지 않는다.
