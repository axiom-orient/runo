# ChatGPTAccount

기존 `ChatGPTAccountSession`의 sign-in/PKCE/localhost callback/Keychain/refresh/sign-out을 소유하는 독립 Apple library입니다. Text·Image·ModelCore에 의존하지 않습니다. endpoint/profile와 공통 bounded transport는 service 경계에서 공유하지만 모델 선택·이미지 의미·Agent 실행을 소유하지 않습니다.

## macOS 콜백 권한

App Sandbox를 사용하는 macOS 앱은 로그인 콜백을 수신하는 실행 타깃의 Signing & Capabilities → App Sandbox → Network에서 Incoming Connections (Server)를 허용한다. 계정 서버에 나가는 요청은 Outgoing Connections (Client)가 필요하다. 배포본은 서명된 앱의 entitlement를 확인한다. SDK 라이브러리는 호스트나 테스트 실행기에 이 권한을 부여할 수 없다.

```sh
codesign -d --entitlements - /path/to/Host.app
```

[Apple의 수신 권한](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.server)과 [송신 권한](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client)은 각각 TCP 연결을 시작하는 방향에 적용된다. 앱의 서명 설정과 관리형 실행 환경의 제한은 별도로 확인한다.

리스너는 IPv4 루프백만 사용한다. 등록된 첫 포트 1455가 사용 중일 때만 1457을 시도한다. 권한 거부는 즉시 호스트에 알린다. 임의 포트, 외부 인터페이스, ATS 예외로 전환하지 않는다. [로컬 검증](../../../Agent/RunoPackage/docs/VERIFICATION.md#macos-웹과-계정-콜백)은 실제 로그인 없이 실행할 수 있다.

## 기존 로그인 사용

```swift
import ChatGPTAccount

let account = try ChatGPTAccountSession(credentialNamespace: "com.example.app")
let authorization = try await account.beginSignIn()
// host가 authorization.authorizationURL을 외부/system browser로 엽니다.
// 기존 localhost callback listener가 redirect를 수신합니다.
let signedInAccount = try await account.completeSignIn(authorization)
let status = try await account.status()
// 명시 취소: try await account.cancelSignIn()
// 명시 로그아웃: try await account.signOut()
```

host가 같은 namespace/account scope에 하나의 actor를 생성하고 Text·Image에 전달해야 합니다. package가 프로세스 전역 registry나 여러 프로세스의 Keychain writer lock을 대신 만들지 않습니다. 기존 namespace를 임의 변경하면 다른 credential slot을 읽게 됩니다. 앱/browser 열기·UI·서명·OS 조건은 host 책임입니다.

로그인 API는 그대로 사용합니다. 새 로그인마다 임의 UUID를 기존 자격 증명과 함께 저장합니다. 토큰을 갱신해도 이 값은 유지합니다. 갱신된 정보가 다른 계정이나 이전에 확인한 사용자와 다르면 저장하지 않습니다. UUID는 대화를 이어 갈 수 있는지 확인하는 데만 쓰며 서비스에 보내지 않습니다.

UUID가 없는 기존 로그인은 별도 쓰기 없이 현재 계정 세션에서 값을 부여합니다. 다음 정상 토큰 갱신 때 같은 값을 저장합니다. 그 전에 앱을 다시 시작한 경우 기존 대화의 전송 범위가 확인되지 않아 새 대화가 필요할 수 있습니다.

catalog/`resolvedModel`/`rateLimits`는 [ChatGPTTextSession](../Text/README.md)으로 이동했습니다. 인증과 서비스 API 이동을 구분한 [현재 계정·텍스트·이미지 경계](../../../docs/adr/0003-split-chatgpt-text-image.md)을 따릅니다.

## 서비스 경계

Text·Image는 `@_spi(Service)`의 opaque authorization lease를 사용합니다. lease는 account epoch와 HTTPS origin에 결속되며 refresh/id token을 service에 내보내지 않습니다. raw bearer 문자열 getter는 추가하지 않았습니다. 같은 epoch에서의 refresh와 계정 교체를 구분하고, transport 재시도가 다른 계정으로 요청을 전환하지 않게 검사합니다. 이 SPI는 일반 host API가 아닙니다.

실제 source는 [AccountSession](Sources/ChatGPTAccount/ChatGPTAccountSession.swift), [Credentials](Sources/ChatGPTAccount/ChatGPTCredentials.swift), [protocol](Sources/ChatGPTAccount/ChatGPTProtocol.swift)이 정본입니다. Swift 6.2 / iOS 17을 선언합니다. 조정 코드와 테스트는 Linux에서도 빌드됩니다. 실제 Keychain/PKCE/callback 구현에는 Apple frameworks가 필요하며, 미지원 환경의 공개 생성자는 `invalidConfiguration`으로 실패합니다. 대체 credential 저장소를 만들지 않습니다.

[Agent Current](../../../Agent/RunoPackage/docs/IMPLEMENTATION_STATUS.md) · [출시 판단](../../../docs/production/QUALIFICATION.md). source 보존 대조와 실제 로그인 성공은 별개이며 실계정은 NOT_RUN입니다.

## Transport 완료 계약

서비스는 `ChatGPTTransport.invocation`이 반환하는 events/cancel/waitForCompletion을 사용한다. production transport는 HTTP task 종료와 session 무효화를 모두 확인한 뒤 완료한다. 요청 실패는 events로, 로컬 완료 불명은 wait port로 전달한다.

사용자 정의 `ChatGPTTransport`는 직접 스트림을 쓰더라도 `stream`과 `invocation`을 모두 구현해야 한다. Account/Text/Image는 `invocation`으로 완료를 확인한다. 프로토콜은 `invocation` 기본 구현을 제공하지 않으며, 단순 EOF/no-op은 transport 완료 증거가 아니다.

하나의 invocation 완료는 account 전체 종료가 아니다. signOut은 credential invalidation이며 모든 병행 서비스 작업의 자동 drain을 보장하지 않는다. host는 각 작업의 완료를 소유해야 한다.

## 인증 수명과 실패

`signOut()`은 새 인증 admission을 막고 credential/authorization epoch를 무효화한 뒤 sign-in과 refresh를 취소·join하고 저장된 credential을 삭제한다. 동시 호출은 같은 cleanup 결과를 기다린다. cleanup caller 취소는 이 순서를 단축하지 않는다. 재로그인은 이전 refresh 종료 전에 새 token을 commit하지 않는다.

종료 증명이 실패하면 재사용을 막고 실패한 operation들을 각각 보존한다. 반복 cleanup으로 보존 기록이 늘지 않도록 failure identity로 합친다. credential 삭제 성공은 native 종료 증명이 아니다. 한 actor/namespace의 보장이며, 여러 actor·프로세스·iCloud 기기의 refresh 직렬화를 보장하지 않는다.

기존 `kSecAttrSynchronizable=true`, `AfterFirstUnlock` 저장 정책은 보존했다. 이 동기화 정책의 rotation/복원/삭제 안전성은 상용 security gate에서 확인해야 한다. device-only 전환을 검증 없이 적용하면 기존 credential migration 계약을 바꾼다.

[구현 리뷰](../../../docs/production/IMPLEMENTATION_REVIEW.md) · [출시 조건](../../../docs/production/QUALIFICATION.md)

## Callback 종료와 독립 검증

Callback I/O는 UI/MainActor와 분리된 전용 serial queue에서 처리한다. listener뿐 아니라 수락한 모든 connection과 미완료 receive/send callback까지 종료가 확인되어야 cancel/wait가 성공한다. 완료 불명은 실패 owner에 보존하며, timeout을 성공으로 바꾸거나 같은 Account의 새 로그인으로 우회하지 않는다. HTTP 200은 callback 수신 알림이지 로그인 성공 표시가 아니다.

순수 parser/ledger 회귀는 이 package의 실제 manifest로 실행한다. Apple의 실제 socket 회귀도 `Tests/ChatGPTAccountTests/LocalhostCallbackServerTests.swift`에 있으므로 Agent 전체 조립이 필요 없다.

```sh
swift test --package-path Providers/ChatGPT/Account -Xswiftc -warnings-as-errors
# 지원 Apple 환경에서만 실제 Network/Darwin suite를 실행한다.
swift test --package-path Providers/ChatGPT/Account --filter CallbackNativeTests -Xswiftc -warnings-as-errors
```

Linux에서 위 filter가 선택한 native 테스트가 0개이면 PASS 증거가 아니다. 실제 gate와 남은 Keychain/PKCE/SDK 검증은 root Qualification을 따른다.

사용자 정의 ChatGPTTransport는 stream과 invocation을 모두 구현해야 한다. stream-only transport를 위한 기본 invocation 구현은 제공하지 않는다.

## 공개 소스 클라이언트

호스트가 생성한 ChatGPTAccountSession 하나를 대화와 읽기 양쪽에 전달한다. 공개 앱에서 처음 구성할 때는 `init(directApplicationName:credentialNamespace:)`를 사용한다. 네임스페이스는 앱과 계정 슬롯별로 고정한다. 기존 Codex 연결과 직접 등록의 서비스 주소·권한·키체인 항목은 분리한다. 같은 표시 이름은 같은 등록을 보장하지 않는다.

기존 연결만 허용하는 검증에서는 `beginSignIn(allowRegistration: false)`를 쓴다. 실제 요청을 만들 때 발급 ID가 없으면 호스트를 새로 만들거나 로그인 화면을 열지 않는다. 앱의 기본 슬롯은 현재 등록이 없을 때만 같은 앱의 구버전 등록을 확인한다. 이전 호스트와 발급 ID, 검증된 사용자 정보가 모두 있을 때만 재인증하며 예전 토큰을 새 슬롯으로 복사하지 않는다.

[등록](Sources/ChatGPTAccount/DirectRegistration.swift)은 기기별 호스트 ID를 먼저 저장한다. 정상 콜백의 발급 ID를 코드 교환 전에 보관하고, [서명과 대상](Sources/ChatGPTAccount/DirectIdentity.swift)·nonce·계정·사용 범위가 맞아야 자격 증명을 저장한다. 직접 등록은 기기 전용 키체인을 쓴다. 이전에 발급된 ID가 유실된 경우 표시 이름으로 복구하지 않는다.

유효한 세션은 그대로 쓰고 만료가 임박하면 같은 세션에서 갱신을 한 번만 실행한다. 일시적 실패는 자격 증명을 유지한다. 영구 거부 시 토큰만 제거하고 같은 ID로 다시 인증한다. 로그아웃은 갱신 토큰 철회를 시도하고 로컬 토큰을 지운다. 원격 철회를 확인하지 못하면 오류를 보고한다. 등록과 사용자 연결 정보는 유지한다. 별도 프로세스 간 갱신 조정이나 다중 계정 선택 화면은 제공하지 않는다.

[OpenAI 등록 절차](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) · [계정과 갱신](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions) · [Apple 키체인 접근 그룹](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)
