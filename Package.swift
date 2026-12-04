// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Scribe",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.7.0"),
    ],
    targets: [
        .executableTarget(
            name: "Scribe",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
                .product(name: "FluidAudio", package: "FluidAudio"),
                "llama",
            ],
            path: "Sources/Scribe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // llama.cpp (MIT) runs the built-in AI cleanup model.
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b12939/llama-b12939-xcframework.zip",
            checksum: "1c4054d74c44ab9749efe86671a3b61c8cf15507ea21a3c57071fd97e8b106f5"
        ),
    ]
)
