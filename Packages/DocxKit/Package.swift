// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DocxKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DocxKit", targets: ["DocxKit"])
    ],
    dependencies: [
        .package(path: "../EZSheetCore"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")
    ],
    targets: [
        .target(
            name: "DocxKit",
            dependencies: [
                "EZSheetCore",
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ]
        ),
        .testTarget(
            name: "DocxKitTests",
            dependencies: ["DocxKit", "EZSheetCore", .product(name: "ZIPFoundation", package: "ZIPFoundation")]
        )
    ]
)
