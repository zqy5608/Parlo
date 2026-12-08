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
    dependencies: [
        // SSH for the optional remote shell. Apple's packages only.
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.15.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: [
        .target(
            name: "ParloKit",
            dependencies: [
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .testTarget(name: "ParloKitTests", dependencies: ["ParloKit"]),
    ]
)
