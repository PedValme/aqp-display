// swift-tools-version: 6.3
// 6.3, not 6.0: with tools 6.0 the Command Line Tools do not load Swift Testing's macro plugin (measured 2026-11-26).
// Not 6.4: GitHub's macOS runners ship Swift 6.3, and an older Xcode lets more people build it.
import PackageDescription

let package = Package(
    name: "aqp-display",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DisplayCore", targets: ["DisplayCore"]),
        .executable(name: "aqp-display", targets: ["aqp-display"]),
        .executable(name: "AQPDisplayMenu", targets: ["AQPDisplayMenu"]),
    ],
    targets: [
        .target(name: "DisplayCore", linkerSettings: [.linkedFramework("CoreDisplay")]),
        .executableTarget(name: "aqp-display", dependencies: ["DisplayCore"]),
        .executableTarget(name: "AQPDisplayMenu", dependencies: ["DisplayCore"]),
        .testTarget(name: "DisplayCoreTests", dependencies: ["DisplayCore", "aqp-display", "AQPDisplayMenu"]),
    ]
)
