// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "RemoteTextExample",
  platforms: [.macOS(.v14), .iOS(.v17)],
  dependencies: [
    .package(path: "../../Model/LanguageModelCore"),
    .package(path: "../../Model/LanguageModelRuntime"),
    .package(path: "../../Providers/RemoteText"),
  ],
  targets: [
    .executableTarget(
      name: "RemoteTextExample",
      dependencies: [
        .product(name: "LanguageModelCore", package: "LanguageModelCore"),
        .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        .product(name: "GoogleInteractionsProvider", package: "RemoteText"),
        .product(name: "ClaudeMessagesProvider", package: "RemoteText"),
      ])
  ])
