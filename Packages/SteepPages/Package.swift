// swift-tools-version: 6.2
import PackageDescription

/// Where the iPhone app's pages live and how they are saved. iPhone only: it
/// is built on UIDocument. Its tests need a simulator, not the app.
let package = Package(
    name: "SteepPages",
    platforms: [.iOS("27.0")],
    products: [.library(name: "SteepPages", targets: ["SteepPages"])],
    dependencies: [.package(path: "../SteepCore")],
    targets: [
        .target(name: "SteepPages", dependencies: ["SteepCore"]),
        .testTarget(name: "SteepPagesTests", dependencies: ["SteepPages", "SteepCore"]),
    ],
    swiftLanguageModes: [.v6]
)
