// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "FordBar",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "FordBar", targets: ["FordBar"]),
    ],
    targets: [
        .target(name: "FordKit"),
        .executableTarget(name: "FordBar", dependencies: ["FordKit"]),
        .testTarget(name: "FordKitTests", dependencies: ["FordKit"]),
    ]
)
