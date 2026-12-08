// swift-tools-version: 6.2

import PackageDescription

// UI-free core of Parlo: wire protocols, streaming and prompt helpers.
// Kept in a package so its tests run on the Mac with `swift test`.
let package = Package(
    name: "ParloKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "ParloKit", targets: ["ParloKit"]),
    ],
    targets: [
        .target(name: "ParloKit"),
        .testTarget(name: "ParloKitTests", dependencies: ["ParloKit"]),
    ]
)
