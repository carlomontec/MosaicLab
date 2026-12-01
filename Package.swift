// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MosaicLab",
    platforms: [
        .macOS(.v13),
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "MosaicLabKit",
            targets: ["MosaicLabKit"]
        ),
        .executable(
            name: "mosaiclab-cli",
            targets: ["mosaiclab-cli"]
        ),
        .executable(
            name: "MosaicLabApp",
            targets: ["MosaicLabApp"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")
    ],
    targets: [
        .target(
            name: "MosaicLabKit",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ],
            path: "Sources/MosaicLabKit"
        ),
        .executableTarget(
            name: "mosaiclab-cli",
            dependencies: ["MosaicLabKit"],
            path: "Sources/mosaiclab-cli"
        ),
        .executableTarget(
            name: "MosaicLabApp",
            dependencies: ["MosaicLabKit"],
            path: "Sources/MosaicLabApp"
        ),
        .testTarget(
            name: "MosaicLabKitTests",
            dependencies: ["MosaicLabKit"],
            path: "Tests/MosaicLabKitTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
