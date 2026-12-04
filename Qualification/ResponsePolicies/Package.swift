// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "ResponsePolicyQualification",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(name: "RunoPackage", path: "../../Agent/RunoPackage"),
    .package(name: "AppleSystemModelProvider", path: "../../Providers/AppleSystemModel"),
  ],
  targets: [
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
