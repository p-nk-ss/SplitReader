// swift-tools-version: 6.2
import PackageDescription

// bergamot-translator as a static-library xcframework behind the C API in include/bergamot_c.h.
// The xcframework is produced by ios/tools/bergamot/build.sh; its Headers carry the header and
// the module map (module BergamotKit, links libc++).
let package = Package(
    name: "BergamotKit",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "BergamotKit", targets: ["BergamotKit"]),
    ],
    targets: [
        .binaryTarget(name: "BergamotKit", path: "BergamotKit.xcframework"),
        .testTarget(name: "BergamotKitTests", dependencies: ["BergamotKit"]),
    ]
)
