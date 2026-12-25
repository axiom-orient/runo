# KnowledgeAgent

호스트가 선택한 한 근거를 기기 내 모델이 승인 후 읽는 선택 패키지다. 여러 자료함 검색에는 [FolioAgentTools](../../../../Knowledge/FolioAgentTools/README.md), 사용자가 직접 선택한 구절의 구독 질문에는 [FolioReadingAgent](../../../../Knowledge/FolioReadingAgent/README.md)를 쓴다.

앱은 저장소, 하나의 기기 모델, 권한 확인 함수와 읽기 전용 CitationTool을 제공한다. 처음에는 create, 재개할 때는 existing을 호출한다. 승인 화면을 복원할 때 recoverApproval(sessionID:)은 에이전트·모델·허용 범위와 대기 중인 호출을 대조한다. 이 단계에서는 도구를 실행하지 않는다. 사용자의 결정을 받은 뒤에만 decide를 호출한다. 같은 세션에 이전 질문을 다시 보내지 않는다.
