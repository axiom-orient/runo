# ChatGPTTextProvider

독립 ChatGPT text ModelRuntime/ModelProviderConnector package다. Agent를 의존하거나 생성하지 않는다.
로그인과 credential은 형제 Account package, text transport는 Text package가 소유한다.

`ChatGPTRuntime.makeRuntime`와 `ChatGPTProviderConnector`는 기존 공개 역할을 유지하며,
실행은 Core descriptor → ClientLanguageModel executor projection → 동일 ModelRuntime으로 이어진다.

`ChatGPTRuntime.makeRuntime`은 모델 목록을 가져올 때부터 선택한 로그인과 대화 범위를 고정한다. 같은 로그인에서 토큰만 갱신하면 대화를 계속할 수 있다. 로그아웃하거나 다시 로그인하면 새 실행기를 만든다. 저장한 대화를 여는 앱은 [계정별 저장과 전송](../../../Agent/RunoPackage/docs/SPEC.md#계정별-저장과-전송)을 따른다.

기존 `ChatGPTAgentFactory`는 [선택형 ChatGPTAgent](../../../Agent/RunoPackage/Packages/ChatGPTAgent/README.md)로 이동했다.
factory 사용자는 `import ChatGPTAgent`를 추가한다. 텍스트 선택이 image capability를 켜지 않는다.

실계정/native 전체 검증 여부는 [출시 판단](../../../docs/production/QUALIFICATION.md)을 따른다.
