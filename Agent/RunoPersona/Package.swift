// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "RunoPersona",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "RunoPersona", targets: ["RunoPersona"])],
  targets: [
    .target(name: "RunoPersona"),
    .testTarget(name: "RunoPersonaTests", dependencies: ["RunoPersona"]),
  ],
  swiftLanguageModes: [.v6]
)
