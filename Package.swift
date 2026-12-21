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
            ]
        ),
        .target(
            name: "ModaAppCore"
        ),
        .target(
            name: "ModaUpdate",
            dependencies: ["ModaDesign", "ModaAppCore", "Sparkle"]
        ),
        .target(
            name: "ModaHotKey",
            dependencies: ["ModaDesign", "ModaAppCore"]
        ),
        .target(
            name: "ModaPermissions",
            dependencies: ["ModaDesign", "ModaAppCore"]
        ),
        .target(
            name: "ModaDiagnostics",
            dependencies: ["ModaDesign", "ModaAppCore"]
        ),
        .target(
            name: "ModaHub",
            dependencies: ["ModaAppCore"]
        ),
        .testTarget(
            name: "ModaDesignTests",
            dependencies: ["ModaDesign", "ModaAppCore"]
        ),
        .testTarget(
            name: "ModaAppCoreTests",
            dependencies: ["ModaAppCore"]
        ),
        .testTarget(
            name: "ModaUpdateTests",
            dependencies: ["ModaUpdate", "ModaAppCore"]
        ),
        .testTarget(
            name: "ModaHotKeyTests",
            dependencies: ["ModaHotKey", "ModaAppCore", "ModaDesign"]
        ),
        .testTarget(
            name: "ModaPermissionsTests",
            dependencies: ["ModaPermissions", "ModaAppCore"]
        ),
        .testTarget(
            name: "ModaDiagnosticsTests",
            dependencies: ["ModaDiagnostics", "ModaAppCore", "ModaDesign", "ModaUpdate"]
        ),
        .testTarget(
            name: "ModaHubTests",
            dependencies: ["ModaHub", "ModaAppCore"],
            resources: [
                .process("Fixtures"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
