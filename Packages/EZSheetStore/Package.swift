// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EZSheetStore",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "EZSheetStore", targets: ["EZSheetStore"])
    ],
    dependencies: [
        .package(path: "../EZSheetCore")
    ],
    targets: [
        .target(
            name: "EZSheetStore",
            dependencies: ["EZSheetCore"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "EZSheetStoreTests",
            dependencies: ["EZSheetStore", "EZSheetCore"]
        )
    ]
)
