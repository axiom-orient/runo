// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [
  .swiftLanguageMode(.v6),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("ImmutableWeakCaptures"),
]

let extensionProducts = [
  "RunoManager",
  "RunoMemory",
  "RunoGoals",
  "RunoEvolution",
  "RunoEvolutionSkills",
  "RunoConsensus",
  "RunoSkills",
  "RunoSkillsWeb",
  "RunoBrowser",
  "RunoHTML",
  "RunoTools",
  "RunoWeb",
]

let modelCore: Target.Dependency = .product(
  name: "LanguageModelCore", package: "LanguageModelCore")
let modelRuntime: Target.Dependency = .product(
  name: "LanguageModelRuntime", package: "LanguageModelRuntime")

let package = Package(
  name: "RunoPackage",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "Runo", targets: ["Runo"])]
    + [.library(name: "RunoDomain", targets: ["RunoDomain"])]
    + extensionProducts.map { .library(name: $0, targets: [$0]) },
  dependencies: [
    .package(name: "LanguageModelCore", path: "../../Model/LanguageModelCore"),
    .package(name: "LanguageModelRuntime", path: "../../Model/LanguageModelRuntime"),
  ],
  targets: [
    .systemLibrary(name: "CSQLite"),

    // Minimum durable-Agent kernel.
    .target(name: "RunoDomain", dependencies: [modelCore], swiftSettings: strict),
    .target(
      name: "RunoExecution",
      dependencies: ["RunoDomain", modelCore, modelRuntime],
      swiftSettings: strict
    ),
    .target(
      name: "RunoStore",
      dependencies: ["RunoDomain", "CSQLite"],
      swiftSettings: strict
    ),
    .target(
      name: "Runo",
      dependencies: [
        modelCore, modelRuntime, "RunoDomain", "RunoExecution", "RunoStore",
      ],
      swiftSettings: strict
    ),

    // Canonical host-facing composition layer. The durable kernel stays provider-neutral;
    // this target owns Agent identity, provider selection, Soul/Memory/Skills workspace assembly.
    .target(
      name: "RunoManager",
      dependencies: ["Runo", "RunoDomain", "RunoSkills", modelCore, modelRuntime],
      resources: [.copy("ResponsePolicies")],
      swiftSettings: strict
    ),

    // Optional subsystems. None are dependencies of the minimum kernel above.
    .target(
      name: "RunoMemoryProjection",
      dependencies: ["CSQLite"],
      swiftSettings: strict
    ),
    .target(
      name: "RunoMemory",
      dependencies: [
        "RunoDomain", "RunoMemoryProjection", "Runo", modelRuntime,
      ],
      swiftSettings: strict
    ),
    .target(
      name: "RunoGoals",
      dependencies: ["RunoDomain", "RunoExecution", modelRuntime],
      swiftSettings: strict
    ),
    .target(
      name: "RunoEvolution",
      dependencies: ["RunoDomain", modelRuntime],
      swiftSettings: strict
    ),
    .target(
      name: "RunoEvolutionSkills",
      dependencies: ["RunoDomain", "RunoEvolution", "RunoSkills"],
      swiftSettings: strict
    ),
    .target(name: "RunoConsensus", dependencies: ["RunoDomain"], swiftSettings: strict),
    .target(name: "RunoTools", dependencies: ["RunoDomain"], swiftSettings: strict),
    .target(name: "RunoSkills", dependencies: ["RunoDomain", modelCore], swiftSettings: strict),
    .target(name: "RunoWebKitRules", swiftSettings: strict),
    .target(
      name: "RunoSkillsWeb",
      dependencies: ["RunoDomain", "RunoSkills", "RunoWebKitRules"],
      swiftSettings: strict
    ),
    .target(name: "RunoBrowser", dependencies: ["RunoDomain", "RunoWebKitRules"], swiftSettings: strict),
    .target(
      name: "RunoHTML",
      dependencies: ["RunoDomain", "RunoBrowser"],
      swiftSettings: strict
    ),
    .target(name: "RunoWeb", dependencies: ["RunoDomain"], swiftSettings: strict),

    .target(
      name: "RunoTestSupport",
      dependencies: ["Runo", "RunoDomain", "RunoExecution", "RunoStore", modelCore, modelRuntime],
      path: "Tests/Support/RunoTestSupport",
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoManagerTests",
      dependencies: [
        "RunoManager", "Runo", "RunoDomain", "RunoSkills", "RunoMemory",
        "RunoTestSupport", modelCore, modelRuntime,
      ],
      resources: [.copy("Fixtures")],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoModelRuntimeTests",
      dependencies: [
        "Runo", "RunoDomain", "RunoExecution", "RunoStore",
        modelCore, modelRuntime,
      ],
      path: "Tests/LanguageModelRuntimeTests",
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoTests",
      dependencies: [
        "Runo", "RunoDomain", "RunoExecution", "RunoStore",
        "RunoTestSupport",
      ],
      swiftSettings: strict
    ),
    .testTarget(name: "RunoDomainTests", dependencies: ["RunoDomain"], swiftSettings: strict),
    .testTarget(
      name: "RunoExecutionTests",
      dependencies: [
        "Runo", "RunoDomain", "RunoExecution", "RunoStore", "RunoTools",
        "RunoMemory", "RunoTestSupport",
      ],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoGoalsTests",
      dependencies: [
        "RunoDomain", "RunoExecution", "RunoStore", "RunoGoals",
        "RunoTestSupport",
      ],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoEvolutionTests",
      dependencies: ["RunoDomain", "RunoEvolution", "RunoTestSupport"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoEvolutionSkillsTests",
      dependencies: [
        "RunoDomain", "RunoEvolution", "RunoEvolutionSkills",
        "RunoSkills",
      ],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoStoreTests",
      dependencies: ["RunoDomain", "RunoStore"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoMemoryTests",
      dependencies: [
        "Runo", "RunoDomain", "RunoMemory", "RunoMemoryProjection",
        "RunoTestSupport",
      ],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoMemoryProjectionTests",
      dependencies: ["RunoMemoryProjection"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoToolsTests",
      dependencies: ["RunoDomain", "RunoTools"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoTestSupportTests",
      dependencies: ["RunoDomain", "RunoTestSupport"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoConsensusTests",
      dependencies: [
        "RunoDomain", "RunoExecution", "RunoStore", "RunoTools",
        "RunoTestSupport", "RunoConsensus",
      ],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoSkillsTests",
      dependencies: ["RunoSkills", "Runo", "RunoDomain", "RunoTestSupport"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoSkillsWebTests",
      dependencies: ["RunoDomain", "RunoSkills", "RunoSkillsWeb"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoBrowserTests",
      dependencies: ["Runo", "RunoBrowser", "RunoDomain", "RunoTestSupport"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoHTMLTests",
      dependencies: ["RunoHTML", "RunoBrowser", "RunoDomain"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "RunoWebTests",
      dependencies: ["RunoWeb", "RunoDomain"],
      swiftSettings: strict
    ),
  ],
  swiftLanguageModes: [.v6]
)
