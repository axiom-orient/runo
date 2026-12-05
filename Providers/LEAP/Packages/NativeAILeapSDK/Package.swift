// swift-tools-version: 6.2
import PackageDescription

// One upstream binary identity for the native provider.
// No installation, residency, inference or cancellation authority lives here.
let package = Package(
  name: "NativeAILeapSDK",
  platforms: [.iOS(.v17), .macOS(.v15)],
  products: [.library(name: "LeapSDK", targets: ["LeapSDK", "inference_engine"])],
  targets: [
    .binaryTarget(
      name: "LeapSDK",
      url: "https://github.com/Liquid4All/leap-sdk/releases/download/v0.11.0-4-SNAPSHOT/LeapSDK.xcframework.zip",
      checksum: "3fd32171f3961d37d065aca3ab0cac682ade30f7bcef6df58bdf298308eeacad"
    ),
    .binaryTarget(
      name: "inference_engine",
      url: "https://github.com/Liquid4All/leap-sdk/releases/download/v0.11.0-4-SNAPSHOT/inference_engine.xcframework.zip",
      checksum: "ff3f676d2de7ac8f1c70e87ba167149b5f1ab6f697141dc39f2a96aef787b98f"
    )
  ]
)
