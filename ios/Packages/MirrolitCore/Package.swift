// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MirrolitCore",
    platforms: [.iOS(.v26), .macOS(.v15)],
    products: [
        .library(name: "MirrolitCore", targets: ["MirrolitCore"]),
    ],
    targets: [
        .target(name: "MirrolitCore"),
        .testTarget(name: "MirrolitCoreTests", dependencies: ["MirrolitCore"]),
    ]
)
