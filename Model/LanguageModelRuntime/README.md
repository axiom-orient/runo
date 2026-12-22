# LanguageModelRuntime

`LanguageModelRuntime`은 **한 model invocation의 admission/cancel/drain과 shared local backend lifetime contract**를 제공하는 독립 package다. `LanguageModelCore`만 의존하며 FoundationModels/vendor/UI/Agent orchestration을 의존하지 않는다.

## 계정을 사용하는 대화

제공자가 실행기를 만들 때 `conversationScope`에 현재 로그인에만 유효한 UUID를 지정할 수 있다. 저장한 대화를 다시 열 때 같은 전송 범위인지 대조하는 용도다. 인증이나 전송 승인은 제공자와 앱이 확인한다. 비밀값·계정 ID·이메일을 사용하지 않는다. 계정 구분이 필요 없는 제공자는 기본값 `nil`을 유지한다. `ModelExecutorStore`는 같은 실행기 구성에 다른 대화 범위가 지정되면 재사용을 거절한다. 계정을 바꿀 때는 새 계정에 연결한 모델을 사용한다.

## 두 owner를 구분한다

- `ModelRuntime`: invocation admission, reservation, cancellation, event validation, terminal/drain, runtime shutdown.
- `LocalBackend`: 한 host-selected backend configuration의 load와 final resident release.

```swift
let runtime = try await backend.load()
let connector = try await backend.providerConnector(displayName: "Selected model")
let registry = try ModelProviderRegistry([connector])
let access = try await registry.acquireRuntime(
  .init(providerID: runtime.providerID, modelID: runtime.modelDescriptor.id)
)

defer { /* async scope에서 try await access.release() */ }
```

Shared connector는 `.borrowed(runtime)`, operation-owned connector는 `.owned(runtime)`을 반환한다. `access.runtime`은 실행 전용 `ModelRuntimeExecution`으로, 예약·실행과 해당 run의 취소만 할 수 있다. `access.release()`는 owned runtime만 닫는다. runtime 전체 취소·종료는 raw `ModelRuntime`을 가진 소유자가 맡는다.

`LocalBackend.shutdown()`은 runtime drain을 먼저 join하고 그 다음 resident release를 수행한다. drain/release 실패는 successful close가 아니며 resources를 failed/quarantined 상태로 유지한다.

`ModelClientWithOwnedInvocation`은 buffered provider가 producer cancellation과 native completion을 runtime에 증명할 수 있게 하는 선택 contract다. stream EOF만으로 native drain 완료를 가정하지 않는다.

## 제공자 등록의 수명

준비·목록·획득은 시작한 등록에 묶인다. 같은 제공자 ID를 등록 해제하고 다시 등록하면 이전 성공 응답을 반환하지 않고 `.sourceUnavailable`로 종료한다. 교체가 준비 중에 일어나면 이전 제공자의 획득을 시작하지 않는다. 획득 중이었다면 늦게 반환된 owned 실행만 종료하고 borrowed 실행은 호스트에 남긴다. 종료 실패는 그대로 반환한다. 이미 전달한 실행과 다른 제공자의 등록에는 영향을 주지 않는다.

## 검증

```sh
swift test -Xswiftc -warnings-as-errors
```

이 테스트는 lifecycle contract를 검증하며 MLX/LEAP/LiteRT 실제 inference 증거가 아니다. Workspace 규범은 [구조](https://github.com/axiom-orient/runo/blob/v0.2.3/docs/ARCHITECTURE.md)와 [계약](https://github.com/axiom-orient/runo/blob/v0.2.3/docs/SPEC.md)를 따른다.

## Descriptor/executor 및 대화

`ClientLanguageModel(client:)`은 기존 exact-request client를 새 LanguageModel contract로 투영한다.
`ModelRuntime(id:model:)`은 기존 client 진입점과 같은 admission/drain authority를 사용한다.
`ModelExecutorStore`는 host 범위의 `(Executor.Type, Configuration)`별 runtime을 재사용한다.

`ModelSession`은 committed transcript와 자신의 delivery Task만 소유한다.
`SessionLedger.reduce`는 pure transition이며 성공·drain 이후 commit, 실패 rollback,
stale generation 차단, response metadata 보존 및 message ID 충돌 방지를 담당한다.
borrowed close는 다른 대화나 model resident를 종료하지 않는다.

`NativeLanguageModels`는 이 ModelSession을 전달하는 선택형 façade다. image/tool effect 실행은 여기에 없다.
