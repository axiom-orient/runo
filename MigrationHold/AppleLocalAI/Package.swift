// swift-tools-version: 6.4
import PackageDescription

// Session policy and FoundationModels only. Vendor packages are explicit host choices.
let package = Package(
  name: "Aco",
  platforms: [.macOS("27.0"), .iOS("27.0")],
  products: [
    .library(name: "AcoCore", targets: ["AcoCore"]),
    .library(name: "Aco", targets: ["Aco"]),
  ],
  targets: [
    .target(name: "AcoCore"),
    .target(name: "Aco", dependencies: ["AcoCore"]),
    .testTarget(name: "AcoCoreTests", dependencies: ["AcoCore"]),
    .testTarget(name: "AcoTests", dependencies: ["Aco"]),
  ],
  swiftLanguageModes: [.v6]
)
