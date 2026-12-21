// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RunoChatUI",
    platforms: [.iOS(.v17), .macOS(.v26)],
    products: [.library(name: "RunoChatUI", targets: ["RunoChatUI"])],
    dependencies: [
        .package(name: "RunoUI", path: ".."),
        .package(name: "ModelHub", path: "../../Model/ModelHub"),
        .package(name: "RunoPackage", path: "../../Agent/RunoPackage"),
        .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
        .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime"),
    ],
    targets: [
        .target(name: "RunoChatUI", dependencies: [
            .product(name: "ModelHub", package: "ModelHub"),
            .product(name: "RunoUI", package: "RunoUI"),
            .product(name: "RunoManager", package: "RunoPackage"),
            .product(name: "Runo", package: "RunoPackage"),
            .product(name: "RunoDomain", package: "RunoPackage"),
            .product(name: "RunoSkills", package: "RunoPackage"),
            .product(name: "LanguageModelCore", package: "LanguageModelCore"),
            .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        ]),
        .testTarget(name: "RunoChatUITests", dependencies: [
            "RunoChatUI",
            .product(name: "RunoSkills", package: "RunoPackage"),
            .product(name: "RunoSkillsWeb", package: "RunoPackage"),
            .product(name: "RunoDomain", package: "RunoPackage"),
            .product(name: "Runo", package: "RunoPackage"),
            .product(name: "LanguageModelCore", package: "LanguageModelCore"),
            .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
