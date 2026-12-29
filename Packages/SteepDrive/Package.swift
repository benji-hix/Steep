// swift-tools-version: 6.2
import PackageDescription

/// Keeps a folder of pages in step with a Google Drive folder, over Google's
/// web interface. It moves bytes: it never parses a page, and knows nothing of
/// the editor or its documents.
let package = Package(
    name: "SteepDrive",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "SteepDrive", targets: ["SteepDrive"])],
    targets: [
        .target(name: "SteepDrive"),
        .testTarget(name: "SteepDriveTests", dependencies: ["SteepDrive"]),
    ],
    swiftLanguageModes: [.v6]
)
