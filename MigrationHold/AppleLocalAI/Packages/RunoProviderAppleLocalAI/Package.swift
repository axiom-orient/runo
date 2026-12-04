// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "RunoProviderAco",
  platforms: [.iOS("27.0"), .macOS("27.0")],
  products: [.library(name: "RunoProviderAco", targets: ["RunoProviderAco"])],
  dependencies: [
    .package(name: "LanguageModelCore", path: "../../../../Model/LanguageModelCore"),
    .package(name: "LanguageModelRuntime", path: "../../../../Model/LanguageModelRuntime"),
    .package(name: "Aco", path: "../.."),
  ],
  targets: [
    .target(
      name: "RunoProviderAco",
      dependencies: [
        .product(name: "LanguageModelCore", package: "LanguageModelCore"),
        .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        .product(name: "Aco", package: "Aco"),
      ]
    ),
    .testTarget(
      name: "RunoProviderAcoTests",
      dependencies: [
        "RunoProviderAco",
        .product(name: "LanguageModelCore", package: "LanguageModelCore"),
        .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        .product(name: "Aco", package: "Aco"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
