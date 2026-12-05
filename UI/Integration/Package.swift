// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RunoUIIntegration",
    platforms: [.iOS("26.5"), .macOS(.v26)],
    products: [.library(name: "RunoUIIntegration", targets: ["RunoUIIntegration"])],
    dependencies: [
        .package(name: "LinoProvider", path: "../../Providers/Lino"),
        .package(name: "RunoUI", path: ".."),
        .package(name: "MLXProvider", path: "../../Providers/MLX"),
        .package(name: "LEAPProvider", path: "../../Providers/LEAP"),
        .package(name: "LiteRTProvider", path: "../../Providers/LiteRT"),
        .package(name: "ModelHub", path: "../../Model/ModelHub"),
        .package(name: "ModelArtifactStore", path: "../../Model/ModelArtifactStore"),
        .package(name: "RunoPackage", path: "../../Agent/RunoPackage"),
        .package(name: "AppleSystemModelProvider", path: "../../Providers/AppleSystemModel"),
        .package(name: "ChatGPTAccount", path: "../../Providers/ChatGPT/Account"),
        .package(name: "ChatGPTTextProvider", path: "../../Providers/ChatGPT/TextProvider"),
        .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
        .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime"),
    ],
    targets: [
        .target(name: "RunoUIIntegration", dependencies: [
            .product(name: "LinoProvider", package: "LinoProvider"),
            .product(name: "RunoUI", package: "RunoUI"),
            .product(name: "MLXProvider", package: "MLXProvider"),
            .product(name: "LEAPProvider", package: "LEAPProvider"),
            .product(name: "LiteRTProvider", package: "LiteRTProvider"),
            .product(name: "ModelHub", package: "ModelHub"),
            .product(name: "ModelArtifactStore", package: "ModelArtifactStore"),
            .product(name: "RunoPresentation", package: "RunoUI"),
            .product(name: "RunoManager", package: "RunoPackage"),
            .product(name: "Runo", package: "RunoPackage"),
            .product(name: "RunoDomain", package: "RunoPackage"),
            .product(name: "RunoSkills", package: "RunoPackage"),
            .product(name: "AppleSystemModelProvider", package: "AppleSystemModelProvider"),
            .product(name: "ChatGPTAccount", package: "ChatGPTAccount"),
            .product(name: "ChatGPTTextProvider", package: "ChatGPTTextProvider"),
            .product(name: "LanguageModelCore", package: "LanguageModelCore"),
            .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        ]),
        .testTarget(name: "RunoUIIntegrationTests", dependencies: ["RunoUIIntegration"]),
    ],
    swiftLanguageModes: [.v6]
)
