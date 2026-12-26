// swift-tools-version: 6.2
import PackageDescription

// BergamotKit is a binary xcframework with iOS slices only, so it is linked for iOS only and the
// Bergamot sources and tests are compiled out elsewhere (`#if canImport(BergamotKit)`): `swift test`
// on macOS runs everything else; the simulator run (see ios/README.md) includes the Bergamot tests.
let package = Package(
    name: "MirrolitData",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "MirrolitData", targets: ["MirrolitData"]),
    ],
    dependencies: [
        .package(path: "../MirrolitCore"),
        .package(path: "../BergamotKit"),
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
    ],
    targets: [
        .target(
            name: "MirrolitData",
            dependencies: [
                .product(name: "MirrolitCore", package: "MirrolitCore"),
                .product(name: "BergamotKit", package: "BergamotKit", condition: .when(platforms: [.iOS])),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "MirrolitDataTests",
            dependencies: [
                "MirrolitData",
                .product(name: "MirrolitCoreTestSupport", package: "MirrolitCore"),
            ]
        ),
    ]
)
