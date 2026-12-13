// swift-tools-version: 6.2
import PackageDescription

let core: Target.Dependency = .product(name: "LanguageModelCore", package: "LanguageModelCore")
let runtime: Target.Dependency = .product(
  name: "LanguageModelRuntime", package: "LanguageModelRuntime")

let package = Package(
  name: "RemoteText",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "ClaudeMessagesProvider", targets: ["ClaudeMessagesProvider"]),
    .library(name: "GoogleInteractionsProvider", targets: ["GoogleInteractionsProvider"]),
  ],
  dependencies: [
    .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
    .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime"),
  ],
  targets: [
    .target(name: "RemoteTextSupport", dependencies: [core]),
    .target(name: "ClaudeMessagesProvider", dependencies: [core, "RemoteTextSupport"]),
    .target(name: "GoogleInteractionsProvider", dependencies: [core, "RemoteTextSupport"]),
    .testTarget(name: "RemoteTextTests", dependencies: [core, runtime, "ClaudeMessagesProvider"]),
    .testTarget(
      name: "GoogleInteractionsTests", dependencies: [core, runtime, "GoogleInteractionsProvider"]),
  ],
  swiftLanguageModes: [.v6]
)
