// swift-tools-version: 6.2
import PackageDescription

// Depends on BergamotKit, a binary xcframework with iOS slices only: build and test this package
// for the iOS simulator with xcodebuild (see ios/README.md), not with `swift test` on macOS.
let package = Package(
    name: "MirrolitData",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "MirrolitData", targets: ["MirrolitData"]),
    ],
    dependencies: [
        .package(path: "../MirrolitCore"),
        .package(path: "../BergamotKit"),
    ],
    targets: [
        .target(
            name: "MirrolitData",
            dependencies: [
                .product(name: "MirrolitCore", package: "MirrolitCore"),
                .product(name: "BergamotKit", package: "BergamotKit"),
            ]
        ),
        .testTarget(name: "MirrolitDataTests", dependencies: ["MirrolitData"]),
    ]
)
