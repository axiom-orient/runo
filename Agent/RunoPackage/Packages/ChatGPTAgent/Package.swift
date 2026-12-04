// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [
  .swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures"),
]
let package = Package(
  name: "ChatGPTAgent", platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "ChatGPTAgent", targets: ["ChatGPTAgent"])],
  dependencies: [
    .package(name: "RunoPackage", path: "../.."),
    .package(name: "ChatGPTAccount", path: "../../../../Providers/ChatGPT/Account"),
    .package(name: "ChatGPTTextProvider", path: "../../../../Providers/ChatGPT/TextProvider"),
    .package(name: "LanguageModelRuntime", path: "../../../../Model/LanguageModelRuntime"),
  ],
  targets: [
    .target(
      name: "ChatGPTAgent",
      dependencies: [
        .product(name: "Runo", package: "RunoPackage"),
        .product(name: "RunoDomain", package: "RunoPackage"),
        .product(name: "RunoManager", package: "RunoPackage"),
        .product(name: "RunoSkills", package: "RunoPackage"),
        .product(name: "ChatGPTAccount", package: "ChatGPTAccount"),
        .product(name: "ChatGPTTextProvider", package: "ChatGPTTextProvider"),
        .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
      ], swiftSettings: strict)
  ], swiftLanguageModes: [.v6]
)
