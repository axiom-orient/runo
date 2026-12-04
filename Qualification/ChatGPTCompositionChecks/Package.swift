// swift-tools-version: 6.2
import PackageDescription
let strict: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("ImmutableWeakCaptures"),
]

let package = Package(
  name: "ChatGPTCompositionChecks",
  platforms: [.iOS(.v17), .macOS(.v15)],
  dependencies: [
    .package(path: "../../Agent/RunoPackage/Packages/ChatGPTAgent"),
    .package(name: "ChatGPTAccount", path: "../../Providers/ChatGPT/Account"),
    .package(name: "ChatGPTText", path: "../../Providers/ChatGPT/Text"),
    .package(name: "ChatGPTImage", path: "../../Providers/ChatGPT/Image"),
    .package(name: "ChatGPTTextProvider", path: "../../Providers/ChatGPT/TextProvider"),
    .package(name: "ChatGPTImageCapability", path: "../../Agent/RunoPackage/Packages/ChatGPTImageCapability"),
    .package(name: "RunoPackage", path: "../../Agent/RunoPackage"),
    .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
    .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime")
  ],
  targets: [.testTarget(name: "ChatGPTCompositionTests", dependencies: [
    .product(name: "ChatGPTAgent", package: "ChatGPTAgent"),
    .product(name: "ChatGPTAccount", package: "ChatGPTAccount"),
    .product(name: "ChatGPTText", package: "ChatGPTText"),
    .product(name: "ChatGPTImage", package: "ChatGPTImage"),
    .product(name: "ChatGPTTextProvider", package: "ChatGPTTextProvider"),
    .product(name: "ChatGPTImageCapability", package: "ChatGPTImageCapability"),
    .product(name: "LanguageModelCore", package: "LanguageModelCore"),
    .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
    .product(name: "Runo", package: "RunoPackage"),
    .product(name: "RunoDomain", package: "RunoPackage"),
    .product(name: "RunoTools", package: "RunoPackage"),
    .product(name: "RunoManager", package: "RunoPackage"),
    .product(name: "RunoSkills", package: "RunoPackage"),
    .product(name: "RunoMemory", package: "RunoPackage"),
    .product(name: "RunoGoals", package: "RunoPackage"),
    .product(name: "RunoEvolution", package: "RunoPackage"),
    .product(name: "RunoConsensus", package: "RunoPackage")
  ], swiftSettings: strict)],
  swiftLanguageModes: [.v6]
)
