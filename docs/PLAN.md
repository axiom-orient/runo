# Runo — PLAN

완료한 변경과 실행 이력은 [Current](IMPLEMENTATION_STATUS.md)와 [구현 리뷰](production/IMPLEMENTATION_REVIEW.md)가 소유한다. 이 문서는 남은 작업만 다룬다.

## 남은 출시 조건

전체 release는 **BLOCKED**다. gate별 현재 판정과 필요한 증거는 [Qualification](production/QUALIFICATION.md) 한 곳에서 관리한다.

- provider·OS·artifact별 취소→settle→재사용→unload와 host background/foreground·종료·복원을 실제 환경에서 확인한다.
- 승인된 실계정의 서비스 오류·quota·취소와 Keychain의 process/device 경쟁·복원·삭제, artifact/Agent 원장의 실제 내구성을 확인한다. 새 로그인이나 외부 효과를 임의 반복하지 않는다.
- ASKAgentTools/MCP는 실제 dependency와 root/adapter/peer 통합 범위를 확인한다. 하위 Knowledge의 이전 결과를 현재 root 성공으로 승계하지 않는다.
- 검증한 revision의 수동 게시와 source archive 대조는 별도 배포 작업이다. 이번 요청은 게시·CI/CD를 포함하지 않는다.

## 조건부 후속

추가 backend·server·독립 repository 분리는 제품 요구가 확정된 경우에만 진행한다. 현재 optional/public API를 사용처 검색 결과만으로 삭제하지 않는다. MigrationHold와 이전 Aco API는 이미 폐기했으며 호환 wrapper·데이터 이행을 재생성하지 않는다. 사용자 데이터·credential·pending/unknown outcome과 필요한 실행 증거는 보존한다.
