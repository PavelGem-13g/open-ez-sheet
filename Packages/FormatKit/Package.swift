// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FormatKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "FormatKit", targets: ["FormatKit"])
    ],
    dependencies: [
        .package(path: "../EZSheetCore"),
        .package(path: "../DocxKit"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")
    ],
    targets: [
        .target(
            name: "FormatKit",
            dependencies: [
                "EZSheetCore",
                "DocxKit",
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ]
        ),
        .testTarget(
            name: "FormatKitTests",
            dependencies: [
                "FormatKit",
                "EZSheetCore",
                "DocxKit",
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ]
        )
    ]
)
