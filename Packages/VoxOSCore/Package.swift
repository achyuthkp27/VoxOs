// swift-tools-version:6.0
import PackageDescription

// What both the app and its feature packages build on: the power and lifecycle state, the
// activity trail, AppleScript, and the shared look. It knows nothing about any feature, and
// depends on nothing but macOS.
let package = Package(
    name: "VoxOSCore",
    platforms: [.macOS("14.4")],
    products: [
        .library(name: "VoxOSCore", targets: ["VoxOSCore"])
    ],
    targets: [
        .target(name: "VoxOSCore")
    ]
)
