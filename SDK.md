# Runo Swift SDK

[루트 패키지](Package.swift)는 Swift tools 6.3, iOS·iPadOS 17 이상, Apple Silicon macOS 26 이상을 대상으로 한다. 앱은 검토한 소스 리비전을 고정하고 필요한 라이브러리만 선택한다. 이 배포 범위는 SDK 소스다. 설치형 앱과 독립 CLI는 포함하지 않는다.

| 필요한 기능 | 제품과 책임 |
| --- | --- |
| 대화 화면 | `RunoView(controller: controller).agentUIStyle(style)`에 [AgentUIStyle](UI/Sources/RunoUI/AIStyle.swift)을 전달한다. 제목·색·글꼴·너비를 앱이 선택한다. 자료함이 필요할 때만 [Runo 앱](Apps/Runo/RunoApp.swift)처럼 자료함 열기와 질문 처리를 연결한다. |
| 개인 지식 질문 | [FolioReadingAgent](Knowledge/FolioReadingAgent/README.md)는 실제 iPhone에서 선택한 Folio 구절만 읽는다. 기존 호스트는 같은 ChatGPTAccountSession을 전달한다. |
| 모델 요청과 실행 | LanguageModelCore와 LanguageModelRuntime에 필요한 공급자를 연결한다. |
| 승인과 복구 | Runo가 세션, 도구 승인과 효과 원장을 관리한다. RunoManager를 선택하면 스킬과 관리형 세션을 조립할 수 있다. |
| 스킬과 웹 | RunoSkills는 스킬 계약을 제공한다. WebKit 실행은 RunoSkillsWeb, 브라우저는 RunoBrowser를 명시적으로 선택한다. |
| 앱과 계정 | 호스트가 대상과 권한을 결정한다. RunoUIIntegration은 계정과 여러 공급자를 함께 연결하므로 최소 SDK만 쓰는 경우에는 필요하지 않다. |

제품을 선택해도 앱의 권한이 부여되지는 않는다. 모델 가용성, 외부 계정, Apple 시스템 기능과 WebKit 실행은 각 사용 환경에서 별도로 확인해야 한다. 루트의 의존성 해석 과정에서는 선택한 제품과 무관한 바이너리까지 내려받을 수 있다. 소비 앱이 자체 의존성 고정 파일을 관리한다.

## 호스트 동작

앱이 이미 제공하는 명령을 `AgentTool(definition:handler:)`로 감싼다. `tools` 또는 `ToolPack` 중 한 곳에 등록한다. `context.sessionID`와 `call.id`를 함께 보존한다. 정의는 기존 관리형 세션에서 유지하되 실행 직전에 대상·판본·권한을 다시 확인한다. 요청이 접수됐다는 사실만으로 성공을 기록하지 않는다.

응답이 유실되면 원래 호출의 `toolEffect`와 `inspectRecovery`를 읽고 수신처의 기록과 대조한다. 미확정 상태에서는 다시 실행하지 않는다. 실제로 확인한 결과만 `resolveToolEffect`로 조정한다.

## 전체 제품

`Runo`, `RunoDomain`, `RunoManager`, `RunoSkills`, `RunoTools`, `RunoSkillsWeb`, `RunoBrowser`, `RunoHTML`, `RunoWeb`, `RunoMemory`, `RunoPersona`, `LanguageModelCore`, `LanguageModelRuntime`, `ModelHub`, `ModelArtifactStore`, `EmbeddingCore`, `LiteRTEmbeddingProvider`, `LiteRTProvider`, `LEAPProvider`, `LinoProvider`, `ClaudeMessagesProvider`, `GoogleInteractionsProvider`, `MLXProvider`, `MLXModelRegistry`, `ChatGPTAccount`, `ChatGPTText`, `ChatGPTTextProvider`, `ChatGPTImage`, `ChatGPTImageCapability`, `AppleSystemModelProvider`, `FolioReadingAgent`, `ASK`, `RunoUI`, `RunoChatUI`, `RunoUIIntegration`, `RunoPresentation`

## iPhone 첨부

- 첨부는 메시지 입력란 위에 놓인다. **+ → 텍스트**로 입력란 위에 바로 쓰고 별도 확인 없이 질문과 함께 보낸다. 글을 편집하거나 ×로 지울 수 있다. 파일과 사진은 눌러서 확인한다.
- iOS의 [입력창](UI/Chat/Sources/RunoChatUI/RunoView.swift)은 [첨부 선택기](UI/Chat/Sources/RunoChatUI/ComposerAttachments.swift)를 제공한다. 사진이나 파일은 여러 개를 한 번에 선택할 수 있다. 직접 입력한 첨부 글과 붙여넣기를 포함해 최대 네 개, 변환 후 합계 8MiB까지 질문 한 건에 담는다. 한 항목이라도 읽지 못하거나 한도를 넘으면 새로 고른 묶음 전체를 추가하지 않고 기존 첨부를 보존한다. Folio 원문 한 건은 별도로 선택한다. 입력창에 바로 붙여넣으면 편집할 수 있다. **+ → 붙여넣기**는 그때만 클립보드에서 글 또는 사진을 읽고 첨부한다.
- 사진과 파일은 원본 한 개당 24MiB까지 읽는다. 사진은 한 장씩 긴 변 최대 2,048픽셀, 최대 2MiB의 JPEG로 변환한다. 사진 네 장을 함께 선택할 수 있다. 이미지가 지원되지 않으면 다른 모델로 재전송하지 않는다. 파일은 UTF-8 글, 사진 또는 복사 가능한 PDF를 받는다. PDF는 100쪽까지 각 쪽의 텍스트를 추출한다. 비어 있는 쪽이 있으면 알리고 중단한다. 글은 항목당 최대 128 KiB다. 원본 파일 경로나 사진 위치를 별도로 보내지 않는다.
- 기본 채팅 화면은 `AgentConfiguration(maxMessageBinaryBytes:)`로 바이너리 한도만 8MiB로 설정한다. 자체 `AgentManager`를 주입할 때는 호스트가 이 한도를 정한다. 모델의 문맥과 지원 형식에 따라 더 낮은 한도가 적용될 수 있다.
- 일반 대화는 `AgentUIController.submit(attachments:)`으로 질문 다음에 첨부를 넣고 세션에 보관한다. 텍스트 전용 첫 스킬과 함께 보낼 수 없다. [앱](Apps/Runo/RunoApp.swift)은 자료 모드에서 선택한 구절 하나를 기준으로 답변을 요청한다. 첨부물은 비교 자료로만 사용한다. 책 버튼을 끄면 원문 없이 첨부로 질문할 수 있다. 두 모드의 초안과 첨부는 분리한다.
