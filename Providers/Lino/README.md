# LinoProvider

Runo의 선택형 무료 서버 AI provider다. 공통 UI에서는 `AgentUIController.onDevice(...)`가 조립하고 전송 동의를 표시한다. 앱의 기존 registry에 직접 붙일 때는 `LinoProviderConnector(configuration:consentStoreURL:)`를 등록하고 수신처를 고지한 명시적 조작에서만 `grantConsent()`를 호출한다. `revokeConsent()`는 이후 요청을 차단한다. 모델 목록도 같은 동의가 필요하다. 같은 동의 파일을 공유하는 화면은 전송 전에 최신 동의 상태를 확인한다. 철회 전에 받은 실행기와 진행 중이던 목록 조회 결과는 다시 허용한 뒤에도 사용하지 않는다. 이전 버전의 동의 파일처럼 동의를 구분하는 UUID가 없으면 다음 사용 전에 한 번 더 동의해야 한다.

기본 경로는 Kilo이며 키 없이 사용할 수 있는 무료 모델만 카탈로그에서 확인한다. 가격은 문자열 전체가 유효한 0일 때만 무료로 인정한다. 기본 우선 모델은 `liquid/lfm-3-1.7b:free`다. 실제 지원 기능·모델·가격은 요청 준비 시 확인하며 알 수 없는 기능은 지원으로 간주하지 않는다. 서버 가용성과 무료 한도는 보장하지 않는다. [공식 인증·무료 조건](https://kilo.ai/docs/gateway/authentication).

- system/Soul, 모든 역할, 도구 호출·결과 ID, 구조화 결과, 출력 한도·deadline을 보존한다.
- 모델 목록과 추론 응답은 수신 중에 4 MiB로 제한한다. HTTP 200과 `application/json`을 확인한다. 리디렉션과 요청한 모델 ID가 다른 답변은 거절한다.
- JSON 응답이 끝나면 한 번에 완료를 알린다. 서버 오류 메시지를 그대로 기록하지 않으며 사용량 제한과 재시도 가능 시각을 구분한다.
- `lino.maxOutputTokens`는 1~262,144의 정수이며 catalog가 `max_tokens`를 지원할 때만 전송한다. 미지원 한도는 추론 요청 전송 전에 거절한다. 출력 바이트 한도와 deadline은 별도로 적용한다.
- 선택한 모델 정보의 `catalogFingerprint`는 JSON key 순서를 고정해 계산한다. 같은 정보는 같은 hash를 가지며 기존 route/model 식별자는 유지한다.
- 취소 후 실제 producer와 HTTP 자식 작업의 정착을 기다린다. HTTP 오류는 drain 실패와 별개다.
- 별도 대화 기록·자동 router·Agent effect owner·계정 저장소를 만들지 않는다.
- 주소·revision 변경은 기존 동의를 재사용하지 못한다. 앱의 허용 origin 밖으로 이동하거나 HTTP redirect를 따르지 않는다.

`RunoLinoTransport`는 Runo 내부의 HTTP 전송 모듈이다. 독립 Lino를 설치하거나 자동으로 갱신하지 않는다. 출처와 변경 범위는 [NOTICE](NOTICE)를 따른다. Vision 인식이 필요한 앱은 독립 Lino를 직접 선택한다.

[이전 서버 선택 기록](../../docs/verification/current/iphone15-selection-20261205/results.json) · [현재 출시 판단](../../docs/production/QUALIFICATION.md)
