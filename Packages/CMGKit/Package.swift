// swift-tools-version: 6.0
import PackageDescription

// CMGKit holds all app logic that has no user interface.
// Each module has one job. See "Repositories" in docs/PLAN.md.
let package = Package(
    name: "CMGKit",
    // The watch app uses only CMGCore (ADR 0064).
    platforms: [.iOS("17.2"), .watchOS(.v10)],
    products: [
        .library(name: "CMGCore", targets: ["CMGCore"]),
        .library(name: "CMGAudio", targets: ["CMGAudio"]),
        .library(name: "CMGSpeech", targets: ["CMGSpeech"]),
        .library(name: "CMGGateway", targets: ["CMGGateway"]),
        .library(name: "CMGTriggers", targets: ["CMGTriggers"]),
        .library(name: "CMGGlasses", targets: ["CMGGlasses"]),
    ],
    dependencies: [
        .package(url: "https://github.com/meta/meta-wearables-dat-ios", exact: "1.2.0"),
    ],
    targets: [
        // State machine, sentence chunker, protocols and models. No Apple audio or speech frameworks.
        .target(name: "CMGCore"),
        // Audio session, route monitor and cue sounds.
        .target(name: "CMGAudio", dependencies: ["CMGCore"]),
        // Speech to text and text to speech. The transcriber reads the input tap of the
        // shared audio engine in CMGAudio (ADR 0024).
        .target(name: "CMGSpeech", dependencies: ["CMGCore", "CMGAudio"]),
        // Gateway client and SSE (server-sent events) parser.
        .target(name: "CMGGateway", dependencies: ["CMGCore"]),
        // One type per trigger source.
        .target(name: "CMGTriggers", dependencies: ["CMGCore"]),
        // The only module that imports Meta's Wearables Device Access Toolkit (Milestone 5).
        .target(name: "CMGGlasses", dependencies: [
            "CMGCore",
            .product(name: "MWDATCore", package: "meta-wearables-dat-ios"),
            .product(name: "MWDATCamera", package: "meta-wearables-dat-ios"),
        ]),
        .testTarget(name: "CMGCoreTests", dependencies: ["CMGCore"]),
        .testTarget(name: "CMGAudioTests", dependencies: ["CMGAudio", "CMGCore"]),
        .testTarget(name: "CMGGatewayTests", dependencies: ["CMGGateway", "CMGCore"]),
        .testTarget(name: "CMGSpeechTests", dependencies: ["CMGSpeech", "CMGCore"]),
        .testTarget(name: "CMGTriggersTests", dependencies: ["CMGTriggers", "CMGCore"]),
    ],
    swiftLanguageModes: [.v6]
)
