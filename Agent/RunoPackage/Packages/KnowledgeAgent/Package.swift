// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "KnowledgeAgent",
    platforms: [.iOS(.v17), .macOS("27.0")],
    products: [
        .library(name: "CitationTool", targets: ["CitationTool"]),
        .library(name: "KnowledgeAgent", targets: ["KnowledgeAgent"])
    ],
    dependencies: [
        .package(name: "LanguageModelCore", path: "../../../../Model/LanguageModelCore"),
        .package(name: "LanguageModelRuntime", path: "../../../../Model/LanguageModelRuntime"),
        .package(name: "RunoPackage", path: "../..")
    ],
    targets: [
        .testTarget(name: "CitationToolTests", dependencies: [
            "CitationTool",
            .product(name: "LanguageModelCore", package: "LanguageModelCore"),
            .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
            .product(name: "RunoDomain", package: "RunoPackage")
        ]),
        .target(name: "CitationTool", dependencies: [
            .product(name: "LanguageModelCore", package: "LanguageModelCore"),
            .product(name: "RunoDomain", package: "RunoPackage")
        ]),
        .target(name: "KnowledgeAgent", dependencies: [
            "CitationTool",
            .product(name: "LanguageModelCore", package: "LanguageModelCore"),
            .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime"),
            .product(name: "RunoDomain", package: "RunoPackage"),
            .product(name: "Runo", package: "RunoPackage"),
            .product(name: "RunoManager", package: "RunoPackage")
        ])
    ]
)
