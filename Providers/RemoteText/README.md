# Google Interactions와 Claude Messages

앱이 이미 사용할 수 있는 텍스트 서비스를 Runo 대화에 연결합니다. 사용할 제공자만 고릅니다. 앱은 서비스 접속과 인증을 맡고, Runo는 모델 요청을 변환하고 응답을 확인합니다.

| 사용할 서비스 | SwiftPM 제품 | 모델 생성 |
| --- | --- | --- |
| Google Interactions | `GoogleInteractionsProvider` | `try GoogleInteractions.model(id: modelID, send: send)` |
| Claude Messages | `ClaudeMessagesProvider` | `try ClaudeMessages.model(id: modelID, send: send)` |

모델과 실행을 직접 조립하려면 `LanguageModelCore`와 `LanguageModelRuntime`도 선택합니다. 모델 실행에는 `ModelRuntime`을, 이어지는 대화에는 `ModelSession`을 사용합니다. 두 제공자는 독립적으로 빌드할 수 있습니다. 어느 쪽도 기본 채팅 화면이나 Agent에 자동 등록되지 않습니다.

## 앱이 제공할 것

- 현재 계정에서 허용한 **정확한 모델 ID**와 그 계정에 연결된 전송 함수를 함께 지정합니다. 계정이 바뀌면 새 모델을 만듭니다. 저장한 대화를 이어 가는 앱에서는 로그인마다 임의의 UUID를 한 번 만들어 `ModelRuntime(id:model:conversationScope:)` 또는 `ModelExecutorStore.runtime(for:conversationScope:)`에 전달하세요. 토큰이나 이메일을 UUID로 사용하지 않습니다.
- `send`는 `@Sendable` 비동기 함수입니다. UTF-8 JSON 요청 본문 하나를 받아 `(status: Int, contentType: String, body: Data)`를 반환합니다. 앱은 대상 주소·인증·접근 권한을 확인합니다. HTTP 상태와 응답의 미디어 유형은 실제 서버 값을 전달합니다. 앱에서 응답을 받는 동안에도 128 KiB 한도를 적용하세요. Runo는 전송 함수가 반환한 본문을 검사합니다.
- 앱이 대화 기록과 시스템 지침을 포함해 전송할 범위를 결정합니다. 해당 서비스에 허용되지 않은 자료는 요청을 만들기 전에 제외합니다. 사용자 입력과 응답을 진단 로그에 남기지 않습니다.
- 전송 함수는 취소에 응답하고 하위 작업을 종료한 후 돌아와야 합니다. 종료 여부를 확인할 수 없다면 `ModelExecutorDrainFailure`로 알립니다. 전송 계층에서 요청을 자동으로 되풀이하지 않습니다.

## Runo가 확인할 것

선택적인 첫 시스템 지침, 앞선 질문과 답변, 마지막 질문만 처리합니다. 사진·음성·도구·구조화 출력처럼 이 제품이 지원하지 않는 입력은 전송 전에 거절합니다. Google은 `store: false`인 Interactions 요청, Claude는 Messages 요청을 만듭니다. Claude의 `max_tokens`는 4,096입니다. 두 제품 모두 스트리밍을 끄고 요청마다 전송 함수를 최대 한 번 호출합니다. 대화를 이을 때는 앞선 대화도 본문에 다시 포함됩니다.

`gemini-` 또는 `claude-`로 시작하고 버전을 명시한 모델 ID를 사용합니다. `latest`나 `auto`처럼 실제 모델을 바꿀 수 있는 선택자는 허용하지 않습니다. 요청과 응답의 JSON 본문은 각각 128 KiB 이하이며, 답변에는 요청의 출력 바이트 한도도 적용합니다. 응답은 HTTP 200과 `application/json`이 필요합니다. 문자 인코딩은 UTF-8입니다.

인증이 필요한 경우(401), 접근이 거부된 경우(403), 사용량 제한에 도달한 경우(429)를 각각 `authenticationRequired`, `policyViolation`, `sourceUnavailable`로 구별합니다. 서버 오류 본문은 사용자에게 전달하지 않습니다.

선택한 모델의 완료된 답변에서 표시할 텍스트만 꺼냅니다. 추론용 내부 정보는 답변에 붙이지 않습니다. 중단·거절·도구 호출·일치하지 않는 모델·빈 답변은 성공으로 돌려주지 않습니다. 실패해도 다른 모델이나 결제 수단으로 바꾸지 않습니다.

## 로그인과 과금

두 제품에는 로그인이나 결제 기능이 없습니다. [Google AI Ultra의 외부 앱 사용](https://aistudio.google.com/docs/google-ai-plan-in-other-apps)은 Google이 명시한 대상 앱에 한정됩니다. [Anthropic의 인증 조건](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use)은 다른 개발자가 만든 앱에서 Claude.ai 개인 구독으로 로그인하거나 사용자의 구독 자격으로 요청을 중계하는 것을 허용하지 않습니다. 앱에서 허용된 서비스와 인증 수단을 먼저 확인하세요.

[로컬 예제](../../Examples/RemoteTextExample/README.md) · [Google 응답 형식](https://github.com/googleapis/python-genai/blob/ea7aaf659be334c2754b8faecf1836690e8cadfc/google/genai/_gaos/types/interactions/interaction.py#L543-L574) · [Claude 응답 형식](https://github.com/anthropics/anthropic-sdk-typescript/blob/9d82dcc9543ea0772980ba8aa00ded6f878b02f6/src/resources/messages/messages.ts#L5145-L5277)
