// swift-tools-version: 6.3
import PackageDescription

var liteRTNativeTargets: [Target] = []
var liteRTBinaryDependencies: [Target.Dependency] = []
#if os(macOS)
liteRTNativeTargets = [
    .binaryTarget(name: "CLiteRTLM", url: "https://github.com/google-ai-edge/LiteRT-LM/releases/download/v0.20.1/CLiteRTLM.xcframework.zip", checksum: "f7f688d9e76d3648a947f1fa750b4435798fedb6aa15d02df617ead4ef5c9d28"),
    .binaryTarget(name: "CLiteRTLM_mac", url: "https://github.com/google-ai-edge/LiteRT-LM/releases/download/v0.20.1/CLiteRTLM_mac.xcframework.zip", checksum: "218b155de9ec297c208033d53644250f535daba7f2338e7830eac4f7c8315095"),
]
liteRTBinaryDependencies = [
    .target(name: "CLiteRTLM", condition: .when(platforms: [.iOS])),
    .target(name: "CLiteRTLM_mac", condition: .when(platforms: [.macOS])),
]
#endif

// Flattened remote distribution graph. Independent subpackage manifests remain
// for local development; the Git package root has no local package dependencies.
let package = Package(
    name: "Runo",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v26)],
    products: [
        .library(name: "Runo", targets: ["Runo"]),
        .library(name: "RunoDomain", targets: ["RunoDomain"]),
        .library(name: "RunoManager", targets: ["RunoManager"]),
        .library(name: "RunoSkills", targets: ["RunoSkills"]),
        .library(name: "RunoTools", targets: ["RunoTools"]),
        .library(name: "RunoSkillsWeb", targets: ["RunoSkillsWeb"]),
        .library(name: "RunoBrowser", targets: ["RunoBrowser"]),
        .library(name: "RunoHTML", targets: ["RunoHTML"]),
        .library(name: "RunoWeb", targets: ["RunoWeb"]),
        .library(name: "RunoMemory", targets: ["RunoMemory"]),
        .library(name: "RunoPersona", targets: ["RunoPersona"]),
        .library(name: "LanguageModelCore", targets: ["LanguageModelCore"]),
        .library(name: "LanguageModelRuntime", targets: ["LanguageModelRuntime"]),
        .library(name: "ModelHub", targets: ["ModelHub"]),
        .library(name: "ModelArtifactStore", targets: ["ModelArtifactStore"]),
        .library(name: "EmbeddingCore", targets: ["EmbeddingCore"]),
        .library(name: "LiteRTEmbeddingProvider", targets: ["LiteRTEmbeddingProvider"]),
        .library(name: "LiteRTProvider", targets: ["LiteRTProvider"]),
        .library(name: "LEAPProvider", targets: ["LEAPProvider"]),
        .library(name: "LinoProvider", targets: ["LinoProvider"]),
        .library(name: "ClaudeMessagesProvider", targets: ["ClaudeMessagesProvider"]),
        .library(name: "GoogleInteractionsProvider", targets: ["GoogleInteractionsProvider"]),
        .library(name: "MLXProvider", targets: ["MLXProvider"]),
        .library(name: "MLXModelRegistry", targets: ["MLXModelRegistry"]),
        .library(name: "ChatGPTAccount", targets: ["ChatGPTAccount"]),
        .library(name: "ChatGPTText", targets: ["ChatGPTText"]),
        .library(name: "ChatGPTTextProvider", targets: ["ChatGPTTextProvider"]),
        .library(name: "ChatGPTImage", targets: ["ChatGPTImage"]),
        .library(name: "ChatGPTImageCapability", targets: ["ChatGPTImageCapability"]),
        .library(name: "AppleSystemModelProvider", targets: ["AppleSystemModelProvider"]),
        .library(name: "FolioReadingAgent", targets: ["FolioReadingAgent"]),
        .library(name: "ASK", targets: ["ASK"]),
        .library(name: "RunoUI", targets: ["RunoUI"]),
        .library(name: "RunoChatUI", targets: ["RunoChatUI"]),
        .library(name: "RunoUIIntegration", targets: ["RunoUIIntegration"]),
        .library(name: "RunoPresentation", targets: ["RunoPresentation"]),
    ],
    dependencies: [
        .package(url: "https://github.com/huggingface/swift-huggingface", exact: "1.0.1", traits: []),
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift", exact: "0.33.0"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0", traits: []),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        .target(name: "FolioReadingAgent", dependencies: [
            .target(name: "ChatGPTAccount"), .target(name: "ChatGPTTextProvider"),
            .target(name: "AppleSystemModelProvider"), .target(name: "LanguageModelCore"),
            .target(name: "LanguageModelRuntime")
        ], path: "Knowledge/FolioReadingAgent/Sources/FolioReadingAgent"),
        .target(name: "RunoPersona", path: "Agent/RunoPersona/Sources/RunoPersona"),
        .target(
            name: "MLXModelRegistry",
            dependencies: [
                .target(name: "ModelArtifactStore"),
                .target(name: "ModelHub"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
            ],
            path: "Providers/MLX/Sources/MLXModelRegistry",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "MLXProvider",
            dependencies: [
                .target(name: "LanguageModelCore"),
                .target(name: "LanguageModelRuntime"),
                .target(name: "ModelArtifactStore"),
                .target(name: "ModelHub"),
                .target(name: "MLXModelRegistry"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXGuidedGeneration", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            path: "Providers/MLX/Sources/MLXProvider",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(name: "EmbeddingCore", path: "Model/EmbeddingCore/Sources/EmbeddingCore"),
        .target(name: "LiteRTNative", path: "Providers/LiteRTNative/Sources/LiteRTNative"),
        .target(name: "LiteRTEmbeddingProvider", dependencies: [.target(name: "EmbeddingCore"), .target(name: "LiteRTNative"), .target(name: "ModelArtifactStore"), .product(name: "HuggingFace", package: "swift-huggingface")] + liteRTBinaryDependencies,
                path: "Providers/LiteRTEmbedding/Sources/LiteRTEmbeddingProvider"),
        .target(name: "LiteRTProvider", dependencies: [
                .target(name: "LanguageModelCore"), .target(name: "LanguageModelRuntime"),
                .target(name: "ModelArtifactStore"), .target(name: "ModelHub"), .target(name: "LiteRTNative"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
            ] + liteRTBinaryDependencies, path: "Providers/LiteRT/Sources/LiteRTProvider",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]),
        .target(
            name: "ASK",
            dependencies: [
                .target(name: "ASKApplication"),
                .target(name: "KnowledgeCore"),
                .target(name: "KnowledgeRuntime"),
                .target(name: "KnowledgeHealth"),
                .target(name: "EvidenceIndex"),
                .target(name: "PageIndex"),
                .target(name: "DocumentCore"),
                .target(name: "WorkWiki"),
                .target(name: "KnowledgePresentation")
            ],
            path: "Knowledge/ASK/Sources/ASK"
        ),
        .target(
            name: "ASKApplication",
            dependencies: [
                .target(name: "KnowledgeRuntime"),
                .target(name: "KnowledgeHealth"),
                .target(name: "EvidenceIndex"),
                .target(name: "WorkWiki")
            ],
            path: "Knowledge/ASK/Packages/ASKApplication/Sources/ASKApplication"
        ),
        .systemLibrary(name: "ASKCSQLite", path: "Knowledge/ASK/Packages/KnowledgeRuntime/Sources/CSQLite"),
        .systemLibrary(name: "CSQLite", path: "Agent/RunoPackage/Sources/CSQLite"),
        .target(
            name: "ChatGPTAccount",
            path: "Providers/ChatGPT/Account/Sources/ChatGPTAccount",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "ChatGPTImage",
            dependencies: [
                .target(name: "ChatGPTAccount")
            ],
            path: "Providers/ChatGPT/Image/Sources/ChatGPTImage",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "ChatGPTTextProvider",
            dependencies: ["ChatGPTAccount", "ChatGPTText", "LanguageModelCore", "LanguageModelRuntime"],
            path: "Providers/ChatGPT/TextProvider/Sources/ChatGPTTextProvider",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "AppleSystemModelProvider",
            dependencies: ["LanguageModelCore", "LanguageModelRuntime"],
            path: "Providers/AppleSystemModel/Sources/AppleSystemModelProvider",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "ChatGPTImageCapability",
            dependencies: [
                .target(name: "RunoDomain"),
                .target(name: "RunoSkills"),
                .target(name: "ChatGPTAccount"),
                .target(name: "ChatGPTImage"),
                .target(name: "LanguageModelCore")
            ],
            path: "Agent/RunoPackage/Packages/ChatGPTImageCapability/Sources/ChatGPTImageCapability",
            resources: [.copy("Resources/ImageCatalog")],
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "ChatGPTText",
            dependencies: [
                .target(name: "ChatGPTAccount"),
                .target(name: "LanguageModelCore")
            ],
            path: "Providers/ChatGPT/Text/Sources/ChatGPTText",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "DecisionMemory",
            dependencies: [
                .target(name: "KnowledgeRuntime"),
                .target(name: "KnowledgeCore")
            ],
            path: "Knowledge/ASK/Packages/KnowledgeRuntime/Sources/DecisionMemory"
        ),
        .target(
            name: "DocumentCore",
            dependencies: [
                .target(name: "MarkdownSyntax")
            ],
            path: "Knowledge/ASK/Packages/DocumentCore/Sources/DocumentCore"
        ),
        .target(
            name: "DocumentRuntime",
            dependencies: [
                .target(name: "DocumentCore")
            ],
            path: "Knowledge/ASK/Packages/DocumentRuntime/Sources/DocumentRuntime"
        ),
        .target(
            name: "EvidenceIndex",
            dependencies: [
                .target(name: "PageIndex")
            ],
            path: "Knowledge/ASK/Packages/EvidenceIndex/Sources/EvidenceIndex"
        ),
        .target(
            name: "KnowledgeCore",
            path: "Knowledge/ASK/Packages/KnowledgeCore/Sources/KnowledgeCore"
        ),
        .target(
            name: "KnowledgeHealth",
            dependencies: [
                .target(name: "KnowledgeRuntime"),
                .target(name: "EvidenceIndex")
            ],
            path: "Knowledge/ASK/Packages/KnowledgeHealth/Sources/KnowledgeHealth"
        ),
        .target(
            name: "KnowledgePresentation",
            dependencies: [
                .target(name: "KnowledgeRuntime"),
                .target(name: "DocumentCore"),
                .target(name: "DocumentRuntime"),
                .target(name: "PageIndex")
            ],
            path: "Knowledge/ASK/Packages/KnowledgePresentation/Sources/KnowledgePresentation"
        ),
        .target(
            name: "KnowledgeRuntime",
            dependencies: [
                .target(name: "KnowledgeCore"),
                .target(name: "ASKCSQLite")
            ],
            path: "Knowledge/ASK/Packages/KnowledgeRuntime/Sources/KnowledgeRuntime"
        ),
        .target(
            name: "LEAPProvider",
            dependencies: [
                .target(name: "LanguageModelCore"),
                .target(name: "LanguageModelRuntime"),
                .target(name: "ModelArtifactStore"),
                .target(name: "ModelHub"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .target(name: "LeapSDK"),
                .target(name: "inference_engine")
            ],
            path: "Providers/LEAP/Sources/LEAPProvider",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(name: "RunoLinoTransport", path: "Providers/Lino/Sources/RunoLinoTransport"),
        .target(name: "LinoProvider", dependencies: ["RunoLinoTransport", "LanguageModelCore", "LanguageModelRuntime"],
                path: "Providers/Lino/Sources/LinoProvider"),
        .target(name: "RemoteTextSupport", dependencies: ["LanguageModelCore"],
                path: "Providers/RemoteText/Sources/RemoteTextSupport"),
        .target(name: "ClaudeMessagesProvider", dependencies: ["LanguageModelCore", "RemoteTextSupport"],
                path: "Providers/RemoteText/Sources/ClaudeMessagesProvider"),
        .target(name: "GoogleInteractionsProvider", dependencies: ["LanguageModelCore", "RemoteTextSupport"],
                path: "Providers/RemoteText/Sources/GoogleInteractionsProvider"),
        .target(
            name: "LanguageModelCore",
            path: "Model/LanguageModelCore/Sources/LanguageModelCore",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "LanguageModelRuntime",
            dependencies: [
                .target(name: "LanguageModelCore")
            ],
            path: "Model/LanguageModelRuntime/Sources/LanguageModelRuntime",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .binaryTarget(name: "inference_engine", url: "https://github.com/Liquid4All/leap-sdk/releases/download/v0.11.0-4-SNAPSHOT/inference_engine.xcframework.zip", checksum: "ff3f676d2de7ac8f1c70e87ba167149b5f1ab6f697141dc39f2a96aef787b98f"),
        .binaryTarget(name: "LeapSDK", url: "https://github.com/Liquid4All/leap-sdk/releases/download/v0.11.0-4-SNAPSHOT/LeapSDK.xcframework.zip", checksum: "3fd32171f3961d37d065aca3ab0cac682ade30f7bcef6df58bdf298308eeacad"),
        .target(
            name: "MarkdownSyntax",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")],
            path: "Knowledge/ASK/Packages/DocumentCore/Sources/MarkdownSyntax"
        ),
        .target(
            name: "ModelArtifactStore",
            path: "Model/ModelArtifactStore/Sources/ModelArtifactStore",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "ModelHub",
            dependencies: [
                .target(name: "LanguageModelCore"),
                .target(name: "LanguageModelRuntime")
            ],
            path: "Model/ModelHub/Sources/ModelHub",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "Runo",
            dependencies: [
                .target(name: "LanguageModelCore"),
                .target(name: "LanguageModelRuntime"),
                .target(name: "RunoDomain"),
                .target(name: "RunoExecution"),
                .target(name: "RunoStore")
            ],
            path: "Agent/RunoPackage/Sources/Runo",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoDomain",
            dependencies: [
                .target(name: "LanguageModelCore")
            ],
            path: "Agent/RunoPackage/Sources/RunoDomain",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoExecution",
            dependencies: [
                .target(name: "LanguageModelCore"),
                .target(name: "RunoDomain"),
                .target(name: "LanguageModelRuntime")
            ],
            path: "Agent/RunoPackage/Sources/RunoExecution",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoManager",
            dependencies: [
                .target(name: "Runo"),
                .target(name: "RunoDomain"),
                .target(name: "RunoSkills"),
                .target(name: "LanguageModelCore"),
                .target(name: "LanguageModelRuntime")
            ],
            path: "Agent/RunoPackage/Sources/RunoManager",
            resources: [.copy("ResponsePolicies")],
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoMemoryProjection",
            dependencies: [.target(name: "CSQLite")],
            path: "Agent/RunoPackage/Sources/RunoMemoryProjection"
        ),
        .target(
            name: "RunoMemory",
            dependencies: ["RunoDomain", "RunoMemoryProjection", "Runo", "LanguageModelRuntime"],
            path: "Agent/RunoPackage/Sources/RunoMemory"
        ),
        .target(
            name: "RunoPresentation",
            path: "UI/Sources/RunoPresentation"
        ),
        .target(
            name: "RunoSkills",
            dependencies: [
                .target(name: "RunoDomain"),
                .target(name: "LanguageModelCore")
            ],
            path: "Agent/RunoPackage/Sources/RunoSkills",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoTools",
            dependencies: [.target(name: "RunoDomain")],
            path: "Agent/RunoPackage/Sources/RunoTools",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoWebKitRules",
            path: "Agent/RunoPackage/Sources/RunoWebKitRules"
        ),
        .target(
            name: "RunoSkillsWeb",
            dependencies: [.target(name: "RunoDomain"), .target(name: "RunoSkills"), .target(name: "RunoWebKitRules")],
            path: "Agent/RunoPackage/Sources/RunoSkillsWeb",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoBrowser",
            dependencies: [.target(name: "RunoDomain"), .target(name: "RunoWebKitRules")],
            path: "Agent/RunoPackage/Sources/RunoBrowser",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoHTML",
            dependencies: [.target(name: "RunoDomain"), .target(name: "RunoBrowser")],
            path: "Agent/RunoPackage/Sources/RunoHTML",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoWeb",
            dependencies: [.target(name: "RunoDomain")],
            path: "Agent/RunoPackage/Sources/RunoWeb",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoStore",
            dependencies: [
                .target(name: "RunoDomain"),
                .target(name: "CSQLite")
            ],
            path: "Agent/RunoPackage/Sources/RunoStore",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("ExistentialAny"), .enableUpcomingFeature("MemberImportVisibility"), .enableUpcomingFeature("ImmutableWeakCaptures")]
        ),
        .target(
            name: "RunoUI",
            dependencies: [
                .target(name: "RunoPresentation")
            ],
            path: "UI/Sources/RunoUI",
            resources: [.process("Resources")]
        ),
        .target(
            name: "RunoChatUI",
            dependencies: [
                "ModelHub",
                "RunoUI",
                "RunoManager",
                "Runo",
                "RunoDomain",
                "RunoSkills",
                "LanguageModelCore",
                "LanguageModelRuntime"
            ],
            path: "UI/Chat/Sources/RunoChatUI"
        ),
        .target(
            name: "RunoUIIntegration",
            dependencies: [
                "RunoChatUI",
                "RunoManager",
                "RunoSkills",
                "Runo",
                "RunoDomain",
                "LanguageModelRuntime",
                "LinoProvider",
                "MLXProvider",
                "LiteRTProvider",
                "LEAPProvider",
                "ModelHub",
                "ModelArtifactStore",
                "AppleSystemModelProvider",
                "ChatGPTAccount",
                "ChatGPTTextProvider"
            ],
            path: "UI/Integration/Sources/RunoUIIntegration"
        ),
        .target(
            name: "PageIndex",
            dependencies: [
                .target(name: "KnowledgeCore"),
                .target(name: "MarkdownSyntax")
            ],
            path: "Knowledge/ASK/Packages/PageIndex/Sources/PageIndex",
            resources: [.process("Resources")]
        ),
        .target(
            name: "WorkWiki",
            dependencies: [
                .target(name: "KnowledgeCore"),
                .target(name: "KnowledgeRuntime"),
                .target(name: "DecisionMemory"),
                .target(name: "EvidenceIndex"),
                .target(name: "PageIndex")
            ],
            path: "Knowledge/ASK/Packages/WorkWiki/Sources/WorkWiki"
        ),
    ] + liteRTNativeTargets,
    swiftLanguageModes: [.v6]
 )
