# Bounded user image input — 2026-12-05

Scope: ChatGPT Responses user-image wire support for the DayPage book planner. Base 52a304edacf9fd3886c60cb5ca2d638d31bfefa4. No account, image-effect or fallback changes.

- `Providers/ChatGPT/Text/Sources/ChatGPTText/ChatGPTToolWireCodec.swift`: `06b675f03e0cf879184fd3e34ec6c25214e68538c3b8ff0774755bf7a7972b14`
- `Providers/ChatGPT/Text/Sources/ChatGPTText/ChatGPTModelClient.swift`: `b73e9838591fbb3ab9a5f474bb77f7dee8291ef07c0eec0f3c718ae78bdc3fa7`
- `Providers/ChatGPT/TextProvider/Sources/ChatGPTTextProvider/ChatGPTRuntime.swift`: `fc22dd24aaf1146401bd20c5b9fb00ef32a0b0845133b43c35d7c9b3f765a784`

Validation on macOS arm64, explicit `--triple arm64-apple-macosx15.0`:

- `swift test --package-path Providers/ChatGPT/Text --triple arm64-apple-macosx15.0 --disable-automatic-resolution -Xswiftc -warnings-as-errors`: PASS, 6 tests including typed image wire, bounds, original text shape, completion/drain.
- `swift build --package-path Providers/ChatGPT/TextProvider --triple arm64-apple-macosx15.0 --disable-automatic-resolution -Xswiftc -warnings-as-errors`: PASS.
- Default leaf macOS target initially failed on pre-existing Duration availability; explicit target matches consumer deployment.
- Live account/image understanding: NOT_RUN. Native consumer qualification belongs to DayPage. These wire fixtures do not prove backend access or visual quality.
- Full SDK release remains BLOCKED as declared by AGENTS.md; this commit qualifies only this bounded change.
