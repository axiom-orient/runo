// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "LocalBackendSmoke",
  platforms: [.macOS("27.0")],
  products: [.executable(name: "LocalBackendSmoke", targets: ["LocalBackendSmoke"])],
  dependencies: [
    .package(name: "RunoPackage", path: "../../../../Agent/RunoPackage"),
    .package(path: "../../../../Model/LanguageModelRuntime"),
    .package(name: "LiteRTProvider", path: "../../../../Providers/LiteRT"),
    .package(path: "../.."),
    .package(path: "../../Packages/RunoProviderAco"),
  ],
  targets: [
    .executableTarget(
      name: "LocalBackendSmoke",
      dependencies: [
        .product(name: "Runo", package: "RunoPackage"),
        .product(name: "RunoManager", package: "RunoPackage"),
        .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        .product(name: "LiteRTProvider", package: "LiteRTProvider"),
        .product(name: "Aco", package: "Aco"),
        .product(
          name: "RunoProviderAco", package: "RunoProviderAco"),
      ])
  ], swiftLanguageModes: [.v6]
)
