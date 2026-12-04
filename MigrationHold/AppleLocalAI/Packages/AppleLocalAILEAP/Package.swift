// swift-tools-version: 6.4
import PackageDescription
let package = Package(
  name: "AcoLEAP",
  platforms: [.macOS("27.0"), .iOS("27.0")],
  products: [.library(name: "AcoLEAP", targets: ["AcoLEAP"])],
  dependencies: [
    .package(name: "NativeAILeapSDK", path: "../../../../Providers/LEAP/Packages/NativeAILeapSDK")
  ],
  targets: [
    .target(name: "AcoLEAP", dependencies: [.product(name: "LeapSDK", package: "NativeAILeapSDK")]),

    .testTarget(name: "AcoLEAPTests", dependencies: ["AcoLEAP"]),
  ],
  swiftLanguageModes: [.v6]
)
