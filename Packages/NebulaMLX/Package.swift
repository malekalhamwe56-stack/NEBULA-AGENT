// swift-tools-version: 6.0
import PackageDescription

// MLX lives in its own package, so the rest of the app builds and tests without compiling it.
let package = Package(
    name: "NebulaMLX",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "MLXBackend", targets: ["MLXBackend"])],
    dependencies: [
        .package(path: "../NebulaKit"),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMinor(from: "3.33.0")),
        .package(url: "https://github.com/ml-explore/mlx-swift", .upToNextMinor(from: "0.33.1")),
        .package(url: "https://github.com/huggingface/swift-transformers", .upToNextMinor(from: "1.4.0")),
    ],
    targets: [
        .target(
            name: "MLXBackend",
            dependencies: [
                .product(name: "AgentCore", package: "NebulaKit"),
                .product(name: "ModelRuntime", package: "NebulaKit"),
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXVLM", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]),
        .testTarget(
            name: "MLXBackendTests",
            dependencies: [
                "MLXBackend",
                .product(name: "AgentCore", package: "NebulaKit"),
                .product(name: "ModelRuntime", package: "NebulaKit"),
                .product(name: "Observability", package: "NebulaKit"),
            ]),
    ],
    swiftLanguageModes: [.v6]
)
