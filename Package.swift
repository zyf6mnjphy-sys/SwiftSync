// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SwiftSync",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SwiftSyncCore", targets: ["SwiftSyncCore"]),
        .executable(name: "SwiftSync", targets: ["SwiftSync"])
    ],
    targets: [
        .target(name: "SwiftSyncCore"),
        .executableTarget(name: "SwiftSync", dependencies: ["SwiftSyncCore"]),
        .testTarget(name: "SwiftSyncTests", dependencies: ["SwiftSyncCore"])
    ]
)
