// swift-tools-version: 6.0
import Foundation
import PackageDescription

let sparkle: Target
if let archive = ProcessInfo.processInfo.environment["MODA_SPARKLE_ARCHIVE"], !archive.isEmpty {
    sparkle = .binaryTarget(name: "Sparkle", path: archive)
} else {
    sparkle = .binaryTarget(
        name: "Sparkle",
        url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
        checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
    )
}

/// Complete concurrency checking while remaining in Swift 5 language mode so the
/// seven downstream Moda apps keep their current source-compatible call sites.
let strictConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("StrictConcurrency"),
]

let package = Package(
    name: "ModaKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ModaDesign", targets: ["ModaDesign"]),
        .library(name: "ModaAppCore", targets: ["ModaAppCore"]),
        .library(name: "ModaUpdate", targets: ["ModaUpdate"]),
        .library(name: "ModaHotKey", targets: ["ModaHotKey"]),
        .library(name: "ModaPermissions", targets: ["ModaPermissions"]),
        .library(name: "ModaDiagnostics", targets: ["ModaDiagnostics"]),
        .library(name: "ModaHub", targets: ["ModaHub"]),
    ],
    targets: [
        sparkle,
        .target(
            name: "ModaDesign",
            dependencies: ["ModaAppCore"],
            resources: [
                .process("Resources"),
            ],
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "ModaAppCore",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "ModaUpdate",
            dependencies: ["ModaDesign", "ModaAppCore", "Sparkle"],
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "ModaHotKey",
            dependencies: ["ModaDesign", "ModaAppCore"],
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "ModaPermissions",
            dependencies: ["ModaDesign", "ModaAppCore"],
            swiftSettings: strictConcurrency
        ),
        .target(name: "CModaDiagnostics"),
        .target(
            name: "ModaDiagnostics",
            dependencies: ["ModaDesign", "ModaAppCore", "CModaDiagnostics"],
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "ModaHub",
            dependencies: ["ModaAppCore"],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ModaDesignTests",
            dependencies: ["ModaDesign", "ModaAppCore"],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ModaAppCoreTests",
            dependencies: ["ModaAppCore"],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ModaUpdateTests",
            dependencies: ["ModaUpdate", "ModaAppCore"],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ModaHotKeyTests",
            dependencies: ["ModaHotKey", "ModaAppCore", "ModaDesign"],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ModaPermissionsTests",
            dependencies: ["ModaPermissions", "ModaAppCore"],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ModaDiagnosticsTests",
            dependencies: ["ModaDiagnostics", "ModaAppCore", "ModaDesign"],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ModaHubTests",
            dependencies: ["ModaHub", "ModaAppCore"],
            resources: [
                .process("Fixtures"),
            ],
            swiftSettings: strictConcurrency
        ),
    ],
    swiftLanguageModes: [.v5]
)
