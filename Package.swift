// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "swift-tedl",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "TEDLKit", targets: ["TEDLKit"]),
    ],
    targets: [
        .target(
            name: "TEDLKit",
            path: "Sources/TEDLKit"
        ),
        .testTarget(
            name: "TEDLKitTests",
            dependencies: ["TEDLKit"],
            path: "Tests/TEDLKitTests"
        ),
    ]
)
