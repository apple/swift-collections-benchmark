// swift-tools-version:6.4

import PackageDescription

let package = Package(
    name: "Kalimba",
    platforms: [.macOS(.v15), .iOS(.v18), .watchOS(.v11), .tvOS(.v18), .visionOS(.v2)],
    products: [
        .library(
            name: "Kalimba",
            targets: ["Kalimba"]),
        .executable(name: "kalimba-benchmark", targets: ["kalimba-benchmark"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-collections-benchmark", from: "0.0.5"),
        .package(url: "https://github.com/apple/swift-collections", from: "1.1.0"),
    ],
    targets: [
        .target(
            name: "Kalimba",
            dependencies: [
                .product(name: "Collections", package: "swift-collections"),
            ]),
        .executableTarget(
            name: "kalimba-benchmark",
            dependencies: [
                "Kalimba",
                .product(name: "CollectionsBenchmark", package: "swift-collections-benchmark")
            ]
        ),
    ]
)
