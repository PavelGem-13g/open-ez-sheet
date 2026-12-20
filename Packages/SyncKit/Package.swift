// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SyncKit",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "SyncKit", targets: ["SyncKit"])
    ],
    dependencies: [
        .package(path: "../EZSheetCore"),
        .package(path: "../EZSheetStore"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")
    ],
    targets: [
        .target(
            name: "SyncKit",
            dependencies: [
                "EZSheetCore",
                "EZSheetStore",
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ],
            linkerSettings: [.linkedFramework("WatchConnectivity", .when(platforms: [.iOS, .watchOS]))]
        ),
        .testTarget(
            name: "SyncKitTests",
            dependencies: [
                "SyncKit",
                "EZSheetCore",
                "EZSheetStore",
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ]
        )
    ]
)
