// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MirrolitCore",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "MirrolitCore", targets: ["MirrolitCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.14.5"),
        // The entry-count check in Parser/Util/ZipReading.swift mirrors ZIPFoundation 0.9.21's own
        // EOCD lookup (its count is not public): re-verify it against the new source on a bump.
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21"),
    ],
    targets: [
        .target(
            name: "MirrolitCore",
            dependencies: [
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]
        ),
        .testTarget(
            name: "MirrolitCoreTests",
            dependencies: [
                "MirrolitCore",
                // Tests build EPUBs (zip archives) with it.
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            // Captured catalog answers, read through `#filePath` like the repository's other fixtures.
            exclude: ["Fixtures"]
        ),
    ]
)
