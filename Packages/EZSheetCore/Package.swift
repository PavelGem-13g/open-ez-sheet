// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EZSheetCore",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "EZSheetCore", targets: ["EZSheetCore"])
    ],
    targets: [
        .target(name: "EZSheetCore"),
        .testTarget(name: "EZSheetCoreTests", dependencies: ["EZSheetCore"])
    ]
)
