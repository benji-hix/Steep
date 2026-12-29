// swift-tools-version: 6.2
import PackageDescription

/// What the Mac and iPhone apps share: the file format, text styling, themes
/// and settings. No windows, menus or editor views.
let package = Package(
    name: "SteepCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "SteepCore", targets: ["SteepCore"])],
    targets: [
        .target(name: "SteepCore", resources: [.process("Resources")]),
        .testTarget(name: "SteepCoreTests", dependencies: ["SteepCore"]),
    ],
    swiftLanguageModes: [.v6]
)
