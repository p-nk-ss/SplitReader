// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MirrolitData",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "MirrolitData", targets: ["MirrolitData"]),
    ],
    dependencies: [
        .package(path: "../MirrolitCore"),
    ],
    targets: [
        .target(
            name: "MirrolitData",
            dependencies: [.product(name: "MirrolitCore", package: "MirrolitCore")]
        ),
        .testTarget(name: "MirrolitDataTests", dependencies: ["MirrolitData"]),
    ]
)
