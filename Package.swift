// swift-tools-version: 6.0
import PackageDescription

/// The simulation core is ALWAYS optimized, even in Debug: an unoptimized Swift
/// number-crunching loop is 5–20× slower, which makes the sim useless to watch.
let fastCore: [SwiftSetting] = [
    .unsafeFlags(["-Ounchecked", "-enforce-exclusivity=unchecked"]),
]

let package = Package(
    name: "Evolution",
    platforms: [.macOS(.v15)], // Intel Mac runs Sequoia 15.x
    products: [
        .executable(name: "Evolution", targets: ["App"]),
        .executable(name: "Headless", targets: ["Headless"]),
    ],
    targets: [
        // Simulation: physics, brains, genes, food, biomes. No UI, no Metal.
        .target(
            name: "Core",
            swiftSettings: fastCore
        ),
        // Metal renderer. Reads Core's arrays, never mutates the sim.
        .target(
            name: "Render",
            dependencies: ["Core"],
            resources: [.copy("Shaders")],
            swiftSettings: fastCore
        ),
        // Console run without graphics: quick checks that the sim lives (population, food, ms/tick).
        .executableTarget(
            name: "Headless",
            dependencies: ["Core"],
            swiftSettings: fastCore
        ),
        // Window, panel, sliders, charts (SwiftUI).
        .executableTarget(
            name: "App",
            dependencies: ["Core", "Render"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
