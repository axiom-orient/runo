// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ResponsePolicyQualification",
  platforms: [.iOS("27.0"), .macOS(.v26)],
  dependencies: [
    .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime"),
    .package(name: "RunoPackage", path: "../../Agent/RunoPackage"),
    .package(name: "AppleSystemModelProvider", path: "../../Providers/AppleSystemModel"),
  ],
  targets: [
    .executableTarget(
      name: "BrowserInteraction",
      dependencies: [.product(name: "RunoBrowser", package: "RunoPackage")]
    ),
    .executableTarget(
      name: "InspectionDraftQualification",
      dependencies: [
        .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        .product(name: "Runo", package: "RunoPackage"),
        .product(name: "RunoManager", package: "RunoPackage"),
        .product(name: "RunoSkills", package: "RunoPackage"),
        .product(name: "AppleSystemModelProvider", package: "AppleSystemModelProvider"),
      ],
      resources: [.copy("AgentResources")],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "DurableLiveQualification",
      dependencies: [
        .product(name: "Runo", package: "RunoPackage"),
        .product(name: "RunoManager", package: "RunoPackage"),
        .product(name: "AppleSystemModelProvider", package: "AppleSystemModelProvider"),
      ]
    ),
    .executableTarget(
      name: "ResponsePolicyQualification",
      dependencies: [
        .product(name: "Runo", package: "RunoPackage"),
        .product(name: "RunoManager", package: "RunoPackage"),
        .product(name: "AppleSystemModelProvider", package: "AppleSystemModelProvider"),
      ],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
  ]
)
