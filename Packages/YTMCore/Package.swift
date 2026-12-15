// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "YTMCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "YTMCore",
            targets: ["YTMCore"]
        ),
    ],
    targets: [
        .target(
            name: "YTMCore"
        ),
        .testTarget(
            name: "YTMCoreTests",
            dependencies: ["YTMCore"]
        ),
    ]
)
