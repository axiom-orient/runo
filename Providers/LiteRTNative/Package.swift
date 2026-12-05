// swift-tools-version: 6.2
import PackageDescription

// Sole source-package owner of the official native binary identity. The root
// flattened manifest mirrors this declaration and is checked by qualification.
let version = "0.20.1"
var products: [Product] = [.library(name: "LiteRTNative", targets: ["LiteRTNative"])]
var targets: [Target] = [.target(name: "LiteRTNative")]
#if os(macOS)
products += [
  .library(name: "CLiteRTLM", targets: ["CLiteRTLM"]),
  .library(name: "CLiteRTLM_mac", targets: ["CLiteRTLM_mac"]),
]
targets += [
  .binaryTarget(name: "CLiteRTLM",
    url: "https://github.com/google-ai-edge/LiteRT-LM/releases/download/v\(version)/CLiteRTLM.xcframework.zip",
    checksum: "f7f688d9e76d3648a947f1fa750b4435798fedb6aa15d02df617ead4ef5c9d28"),
  .binaryTarget(name: "CLiteRTLM_mac",
    url: "https://github.com/google-ai-edge/LiteRT-LM/releases/download/v\(version)/CLiteRTLM_mac.xcframework.zip",
    checksum: "218b155de9ec297c208033d53644250f535daba7f2338e7830eac4f7c8315095"),
]
#endif
let package = Package(
  name: "LiteRTNative",
  platforms: [.iOS(.v17), .macOS(.v15)],
  products: products, targets: targets, swiftLanguageModes: [.v6]
)
