// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FunkCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "FunkCore", targets: ["FunkCore"]),
    ],
    targets: [
        .target(name: "FunkCore"),
        .testTarget(name: "FunkCoreTests", dependencies: ["FunkCore"]),
    ]
)
