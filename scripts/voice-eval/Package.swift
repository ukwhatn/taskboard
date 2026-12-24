// swift-tools-version: 6.2
// 音声入力の認識と校正を、音声ファイルで比べる（README.md）。認識の部品はアプリのファイルを、speech.cpp の framework は scripts/fetch-speech.sh が組んだものを symlink で読む
import PackageDescription

let package = Package(
    name: "voice-eval",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(name: "taskboard", path: "../.."),
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
    ],
    targets: [
        .binaryTarget(name: "SpeechCpp", path: "SpeechCpp.xcframework"),
        .executableTarget(
            name: "VoiceEval",
            dependencies: [
                .product(name: "TaskboardKit", package: "taskboard"),
                .product(name: "TaskboardDaemon", package: "taskboard"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                "SpeechCpp",
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
