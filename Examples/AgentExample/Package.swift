// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AgentExample",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../../Agent/RunoPackage"),
        .package(path: "../../Model/LanguageModelRuntime")
    ],
    targets: [.executableTarget(name: "AgentExample", dependencies: [
        .product(name: "Runo", package: "RunoPackage"),
        .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime")
    ])]
)
