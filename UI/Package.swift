// swift-tools-version: 6.2
import PackageDescription

// Optional rendering and immutable view inputs; no runtime, provider or knowledge dependencies.
let package = Package(
    name: "RunoUI",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v15)],
    products: [
        .library(name: "RunoUI", targets: ["RunoUI"]),
        .library(name: "RunoPresentation", targets: ["RunoPresentation"]),
    ],
    targets: [
        .target(name: "RunoPresentation"),
        .target(name: "RunoUI", dependencies: ["RunoPresentation"], resources: [.process("Resources")]),
        .testTarget(name: "RunoPresentationTests", dependencies: ["RunoPresentation", "RunoUI"]),
    ],
    swiftLanguageModes: [.v6]
)
