// swift-tools-version: 6.0
import PackageDescription

// The agent core has no Apple-only dependency, so it also builds and tests on Linux.
// Everything that touches UIKit, Speech, Vision, WebKit or EventKit is Apple-only.

let coreTargets: [Target] = [
    .target(name: "AgentCore"),
    .target(name: "Observability", dependencies: ["AgentCore"]),
    .target(name: "PermissionManager", dependencies: ["AgentCore"]),
    .target(name: "ActionRegistry", dependencies: ["AgentCore", "PermissionManager"]),
    .target(name: "AgentPlanner", dependencies: ["AgentCore"]),
    .target(name: "Persistence", dependencies: ["AgentCore"]),
    .target(name: "AgentMemory", dependencies: ["AgentCore", "AgentPlanner", "Persistence"]),
    .target(name: "ModelRuntime", dependencies: ["AgentCore", "Observability"]),
    .target(
        name: "AgentExecutor",
        dependencies: [
            "AgentCore", "AgentPlanner", "ActionRegistry", "AgentMemory", "ModelRuntime", "Observability",
        ]),
    .target(
        name: "TestSupport",
        dependencies: ["AgentCore", "ModelRuntime", "PermissionManager", "Persistence", "AgentExecutor"]),
    .testTarget(name: "AgentCoreTests", dependencies: ["AgentCore"]),
    .testTarget(name: "AgentPlannerTests", dependencies: ["AgentPlanner", "TestSupport"]),
    .testTarget(
        name: "AgentExecutorTests",
        dependencies: ["AgentExecutor", "ActionRegistry", "TestSupport"]),
    .testTarget(name: "ModelRuntimeTests", dependencies: ["ModelRuntime", "TestSupport"]),
    .testTarget(name: "AgentMemoryTests", dependencies: ["AgentMemory", "Persistence", "TestSupport"]),
    .testTarget(
        name: "EvaluationTests",
        dependencies: ["AgentPlanner", "AgentExecutor", "TestSupport"],
        resources: [.process("Fixtures")]),
]

let coreProducts: [Product] = [
    .library(name: "AgentCore", targets: ["AgentCore"]),
    .library(name: "ModelRuntime", targets: ["ModelRuntime"]),
    .library(name: "Observability", targets: ["Observability"]),
]

#if os(Linux)
let targets = coreTargets
let products = coreProducts
#else
let targets = coreTargets + [
    .target(name: "FoundationModelsBackend", dependencies: ["AgentCore", "ModelRuntime"]),
    .target(name: "VisionEngine", dependencies: ["AgentCore", "AgentPlanner"]),
    .target(name: "VoiceEngine", dependencies: ["AgentCore", "AgentPlanner"]),
    .target(name: "BrowserAgent", dependencies: ["AgentCore", "AgentPlanner"]),
    .target(name: "ShortcutBridge", dependencies: ["AgentCore"]),
    .target(
        name: "SystemActions",
        dependencies: [
            "AgentCore", "AgentPlanner", "ActionRegistry", "PermissionManager", "BrowserAgent",
            "VisionEngine", "ShortcutBridge", "AgentMemory",
        ]),
    .target(name: "DesignSystem", resources: [.process("Shaders")]),
    .target(
        name: "AppShell",
        dependencies: [
            "AgentCore", "AgentPlanner", "AgentExecutor", "AgentMemory", "ActionRegistry",
            "ModelRuntime", "FoundationModelsBackend", "VisionEngine", "VoiceEngine", "BrowserAgent",
            "ShortcutBridge", "SystemActions", "PermissionManager", "Persistence", "Observability",
            "DesignSystem",
        ],
        resources: [.process("Resources")]),
    .testTarget(
        name: "PlatformTests",
        dependencies: [
            "VisionEngine", "VoiceEngine", "BrowserAgent", "ShortcutBridge", "SystemActions",
            "Persistence", "AppShell", "DesignSystem", "TestSupport",
        ]),
]
let products = coreProducts + [
    .library(name: "AppShell", targets: ["AppShell"]),
    .library(name: "DesignSystem", targets: ["DesignSystem"]),
]
#endif

let package = Package(
    name: "NebulaKit",
    defaultLocalization: "en",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v6]
)
