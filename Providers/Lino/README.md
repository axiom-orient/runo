# LinoProvider

Runo의 선택형 무료 서버 AI provider다. 공통 UI에서는 `AgentUIController.onDevice(...)`가 조립하고 전송 동의를 표시한다. 앱의 기존 registry에 직접 붙일 때는 `LinoProviderConnector(configuration:consentStoreURL:)`를 등록하고 수신처를 고지한 명시적 조작에서만 `grantConsent()`를 호출한다. `revokeConsent()`는 이후 요청을 차단한다.

기본 경로는 Kilo이며 키 없이 사용할 수 있는 무료 모델만 카탈로그에서 확인한다. 기본 우선 모델은 `liquid/lfm-3-1.7b:free`다. 실제 지원 기능·모델·가격은 요청 준비 시 확인하며 알 수 없는 기능은 지원으로 간주하지 않는다. 서버 가용성과 무료 한도는 보장하지 않는다. [공식 인증·무료 조건](https://kilo.ai/docs/gateway/authentication).

- system/Soul, 모든 역할, 도구 호출·결과 ID, 구조화 결과, 출력 한도·deadline을 보존한다.
- JSON 완료를 실제 완료 이벤트로 전달하며 token streaming을 선언하지 않는다.
- `lino.maxOutputTokens`는 1~262,144의 정수이며 catalog가 `max_tokens`를 지원할 때만 전송한다. 미지원 한도는 추론 요청 전송 전에 거절한다. 출력 바이트 한도와 deadline은 별도로 적용한다.
- 선택한 모델 정보의 `catalogFingerprint`는 JSON key 순서를 고정해 계산한다. 같은 정보는 같은 hash를 가지며 기존 route/model 식별자는 유지한다.
- 취소 후 실제 producer와 HTTP 자식 작업의 정착을 기다린다. HTTP 오류는 drain 실패와 별개다.
- 별도 대화 기록·자동 router·Agent effect owner·계정 저장소를 만들지 않는다.
- 주소·revision 변경은 기존 동의를 재사용하지 못한다. 앱의 허용 origin 밖으로 이동하거나 HTTP redirect를 따르지 않는다.

`RunoLinoTransport`는 외부 product가 아닌 stateless 소스 snapshot이다. 공개 확인한 Lino revision과 로컬 추가·제외 범위는 [NOTICE](NOTICE), 파일 hash는 [실행 출처](../../docs/verification/current/lino-integration-20261204/source-provenance.json)를 따른다. `../lino`나 개발기 절대경로 의존성은 없다. Lino의 기존 단순 API는 유지하고 추가한 `Inference.swift`만 원본 작업 트리에도 남겼다.

[iPhone 15 실제 연결 검증](../../docs/verification/current/lino-integration-20261204/REPORT.md). 이 검증은 전체 release gate를 대체하지 않는다.

[통합 검토와 세 결함 수정](../../docs/verification/current/lino-review-20261204/REPORT.md)은 별도 Mac 회귀 검사의 범위다. 후속 변경을 이전 실기기 PASS로 인증하지 않는다.
