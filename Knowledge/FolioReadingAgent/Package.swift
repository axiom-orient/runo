// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "FolioReadingAgent",
  platforms: [.iOS(.v17), .macOS("26.0")],
  products: [.library(name: "FolioReadingAgent", targets: ["FolioReadingAgent"])],
  dependencies: [
    .package(name: "ChatGPTAccount", path: "../../Providers/ChatGPT/Account"),
    .package(name: "ChatGPTTextProvider", path: "../../Providers/ChatGPT/TextProvider"),
    .package(name: "AppleSystemModelProvider", path: "../../Providers/AppleSystemModel"),
    .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime"),
    .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
  ],
  targets: [
    .target(name: "FolioReadingAgent", dependencies: [
      .product(name: "ChatGPTAccount", package: "ChatGPTAccount"),
      .product(name: "ChatGPTTextProvider", package: "ChatGPTTextProvider"),
      .product(name: "AppleSystemModelProvider", package: "AppleSystemModelProvider"),
      .product(name: "LanguageModelCore", package: "LanguageModelCore"),
      .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
    ]),
    .testTarget(name: "ReadingTests", dependencies: [
      "FolioReadingAgent",
      .product(name: "LanguageModelCore", package: "LanguageModelCore"),
      .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
    ]),
  ]
)
