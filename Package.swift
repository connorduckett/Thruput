// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Thruput",
    platforms: [.macOS(.v14)],
    targets: [
        // Real-time audio engine and plugin DSP. Plain C API, no dependencies outside macOS.
        .target(
            name: "TPEngine",
            path: "Sources/TPEngine",
            cxxSettings: [.unsafeFlags(["-O3", "-ffast-math", "-fno-finite-math-only"])],
            linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("Accelerate"), .linkedFramework("CoreFoundation")]
        ),
        .executableTarget(name: "Thruput", dependencies: ["TPEngine"], path: "Sources/Thruput"),
        // Offline engine tests: `swift run -c release EngineTests`
        .executableTarget(name: "EngineTests", dependencies: ["TPEngine"], path: "Sources/EngineTests"),
    ],
    cxxLanguageStandard: .cxx20
)
