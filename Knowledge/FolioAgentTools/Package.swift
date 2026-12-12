// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "FolioAgentTools",
  platforms: [.iOS(.v17), .macOS("27.0")],
  products: [.library(name: "FolioAgentTools", targets: ["FolioAgentTools"])],
  dependencies: [
    .package(url: "https://github.com/axiom-orient/Folio.git", exact: "0.8.0"),
    .package(name: "RunoPackage", path: "../../Agent/RunoPackage"),
    .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
  ],
  targets: [
    .target(name: "FolioAgentTools", dependencies: [
      .product(name: "FolioCore", package: "Folio"),
      .product(name: "RunoDomain", package: "RunoPackage"),
      .product(name: "LanguageModelCore", package: "LanguageModelCore"),
    ]),
    .testTarget(name: "FolioAgentToolsTests", dependencies: [
      "FolioAgentTools",
      .product(name: "FolioCore", package: "Folio"),
      .product(name: "RunoDomain", package: "RunoPackage"),
    ]),
  ],
  swiftLanguageModes: [.v6]
)
