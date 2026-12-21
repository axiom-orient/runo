# Runo Swift SDK

[루트 패키지](Package.swift)는 Swift tools 6.3, iOS·iPadOS 17 이상, Apple Silicon macOS 26 이상을 대상으로 한다. 앱은 검토한 소스 리비전을 고정하고 필요한 라이브러리만 선택한다. 이 배포 범위는 SDK 소스다. 설치형 앱과 독립 CLI는 포함하지 않는다.

| 필요한 기능 | 제품과 책임 |
| --- | --- |
| 모델 요청과 실행 | LanguageModelCore와 LanguageModelRuntime에 필요한 공급자를 연결한다. |
| 승인과 복구 | Runo가 세션, 도구 승인과 효과 원장을 관리한다. RunoManager를 선택하면 스킬과 관리형 세션을 조립할 수 있다. |
| 스킬과 웹 | RunoSkills는 스킬 계약을 제공한다. WebKit 실행은 RunoSkillsWeb, 브라우저는 RunoBrowser를 명시적으로 선택한다. |
| 앱과 계정 | 호스트가 대상과 권한을 결정한다. RunoUIIntegration은 계정과 여러 공급자를 함께 연결하므로 최소 SDK만 쓰는 경우에는 필요하지 않다. |

제품을 선택해도 앱의 권한이 부여되지는 않는다. 모델 가용성, 외부 계정, Apple 시스템 기능과 WebKit 실행은 각 사용 환경에서 별도로 확인해야 한다. 루트의 의존성 해석 과정에서는 선택한 제품과 무관한 바이너리까지 내려받을 수 있다. 소비 앱이 자체 의존성 고정 파일을 관리한다.

## 호스트 동작

앱이 이미 제공하는 명령을 `AgentTool(definition:handler:)`로 감싼다. `tools` 또는 `ToolPack` 중 한 곳에 등록한다. `context.sessionID`와 `call.id`를 함께 보존한다. 정의는 기존 관리형 세션에서 유지하되 실행 직전에 대상·판본·권한을 다시 확인한다. 요청이 접수됐다는 사실만으로 성공을 기록하지 않는다.

응답이 유실되면 원래 호출의 `toolEffect`와 `inspectRecovery`를 읽고 수신처의 기록과 대조한다. 미확정 상태에서는 다시 실행하지 않는다. 실제로 확인한 결과만 `resolveToolEffect`로 조정한다.

## 전체 제품

`Runo`, `RunoDomain`, `RunoManager`, `RunoSkills`, `RunoTools`, `RunoSkillsWeb`, `RunoBrowser`, `RunoHTML`, `RunoWeb`, `RunoMemory`, `RunoPersona`, `LanguageModelCore`, `LanguageModelRuntime`, `ModelHub`, `ModelArtifactStore`, `EmbeddingCore`, `LiteRTEmbeddingProvider`, `LiteRTProvider`, `LEAPProvider`, `LinoProvider`, `ClaudeMessagesProvider`, `GoogleInteractionsProvider`, `MLXProvider`, `MLXModelRegistry`, `ChatGPTAccount`, `ChatGPTText`, `ChatGPTTextProvider`, `ChatGPTImage`, `ChatGPTImageCapability`, `AppleSystemModelProvider`, `ASK`, `RunoUI`, `RunoChatUI`, `RunoUIIntegration`, `RunoPresentation`
