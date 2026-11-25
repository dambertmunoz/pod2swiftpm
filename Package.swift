// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "pod2swiftpm",
    platforms: [.macOS(.v12), .iOS(.v15)],
    products: [
        .library(name: "Pod2SwiftPMKit", targets: ["Pod2SwiftPMKit"]),
        .executable(name: "pod2swiftpm", targets: ["pod2swiftpm-cli"]),
    ],
    targets: [
        .target(name: "Pod2SwiftPMKit"),
        .executableTarget(name: "pod2swiftpm-cli", dependencies: ["Pod2SwiftPMKit"]),
        .testTarget(name: "Pod2SwiftPMKitTests", dependencies: ["Pod2SwiftPMKit"]),
    ]
)
