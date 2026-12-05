// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "LinoProvider", platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "LinoProvider", targets: ["LinoProvider"])],
  dependencies: [
    .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
    .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime"),
  ],
  targets: [
    .target(name: "RunoLinoTransport"),
    .target(name: "LinoProvider", dependencies: ["RunoLinoTransport",
      .product(name: "LanguageModelCore", package: "LanguageModelCore"),
      .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime")]),
    .testTarget(name: "LinoProviderTests", dependencies: ["LinoProvider", "RunoLinoTransport"]),
  ], swiftLanguageModes: [.v6])
