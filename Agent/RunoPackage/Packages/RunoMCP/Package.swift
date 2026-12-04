// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("ImmutableWeakCaptures"),
]

let package = Package(
  name: "RunoMCP",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "RunoMCP", targets: ["RunoMCP"])],
  dependencies: [
    .package(name: "RunoPackage", path: "../.."),
    .package(url: "https://github.com/axiom-orient/swiftMcp.git", exact: "0.4.2"),
  ],
  targets: [
    .target(
      name: "RunoMCP",
      dependencies: [
        .product(name: "RunoDomain", package: "RunoPackage"),
        .product(name: "MCP", package: "swiftmcp"),
      ],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoMCPTests",
      dependencies: [
        "RunoMCP",
        .product(name: "RunoDomain", package: "RunoPackage"),
        .product(name: "MCP", package: "swiftmcp"),
      ],
      swiftSettings: strict
    ),
  ],
  swiftLanguageModes: [.v6]
)
