# 네트워크 없이 텍스트 모델 연결하기

두 제공자의 요청 변환과 Runo 실행 흐름을 확인하는 개발용 예제입니다. **응답은 코드에 지정한 예시입니다.** 계정 로그인이나 구독을 사용하지 않습니다. 예제를 실행해도 Google이나 Anthropic에 질문을 보내지 않습니다.

macOS 14 이상에서 Swift 6.2 이상을 사용합니다. Apple Silicon Mac에서 저장소 루트 또는 예제 소스 묶음을 푼 디렉터리로 이동해 실행하세요.

```sh
swift run --package-path Examples/RemoteTextExample RemoteTextExample
```

두 줄 모두 `[Local fixture]`로 시작하고 답이 `42`로 표시됩니다.

앱에서는 [선택한 제공자](../../Providers/RemoteText/README.md)에 해당 서비스에서 허용한 모델 ID와 앱의 전송 함수를 전달하세요. 예제 실행 파일이나 다른 제공자를 함께 설치할 필요가 없습니다.
