# Production research

## 현재 기준 · 2026-12-04

모델·SDK·서비스 상수의 근거는 [최신 리서치](../RESEARCH.md#최신-모델sdk설정--2026-12-04), 배포 버전은 [현재 의존성](../PACKAGING.md#current-dependencies--2026-12-04)이 소유한다. 외부 출처는 설계와 선정 근거다. 실제 기기와 계정의 실행 여부는 [출시 판단](QUALIFICATION.md)에서 구분한다.

## 과거 callback 조사 · 2026-09-20

- [Apple Network queue·connection 수명](https://developer.apple.com/videos/play/wwdc2018/715/): listener·accepted connection·pending I/O를 별도로 소유한다.
- [Swift cooperative cancellation](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0304-structured-concurrency.md): 취소 신호와 native join을 구분한다.
- [RFC 9112](https://www.rfc-editor.org/rfc/rfc9112.html): HTTP request framing을 byte 경계로 검증한다.
- [RFC 8252](https://www.rfc-editor.org/rfc/rfc8252.html): 기존 native OAuth·PKCE·loopback redirect 계약을 보존한다.

16 KiB 요청 예산·8개 admission·5초 drain 상한은 내부 정책이며 위 표준이 정한 숫자가 아니다. 미증명 drain은 sticky failure로 남는다. 과거 상세 입력은 [동결된 원문](../../design-input/production-readiness-20260920/README.md)에 보존하며, 당시 pin·MigrationHold·환경 설명을 현재 지침으로 사용하지 않는다.
