// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VibeaseMusic",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS("15.0")],
    products: [
        .executable(name: "VibeaseMusic", targets: ["VibeaseMusic"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.5"),
    ],
    targets: [
        .executableTarget(
            name: "VibeaseMusic",
            dependencies: [
                "SamplerCore",
                "SamplerUI",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/VibeaseMusic",
            // .lproj tables are copied into Contents/Resources by build-app.sh
            // so Bundle.main lookups work without Bundle.module plumbing.
            exclude: ["Resources"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
            linkerSettings: [
                // Sparkle.framework is embedded in Contents/Frameworks by Scripts/build-app.sh.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        // Real-time audio kernel. C++ so the render path never touches ARC or Swift runtime locks.
        .target(
            name: "SamplerDSP",
            path: "Sources/SamplerDSP",
            cxxSettings: [
                // Debug builds must still render 64 voices inside a 128-frame buffer.
                .unsafeFlags(["-O3"]),
            ]
        ),
        .target(
            name: "SamplerCore",
            dependencies: ["SamplerDSP"],
            path: "Sources/SamplerCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "SamplerUI",
            dependencies: ["SamplerCore"],
            path: "Sources/SamplerUI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Development host: opens the sampler with synthetic data, no account or network needed.
        .executableTarget(
            name: "SamplerPlayground",
            dependencies: ["SamplerCore", "SamplerUI"],
            path: "Sources/SamplerPlayground",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SamplerCoreTests",
            dependencies: ["SamplerCore", "SamplerDSP"],
            path: "Tests/SamplerCoreTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    cxxLanguageStandard: .cxx20
)
