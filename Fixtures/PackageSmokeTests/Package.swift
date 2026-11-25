// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PackageSmokeTests",
    platforms: [.macOS(.v12)],
    dependencies: [.package(path: "../Consumer/Staged/AuroraKit")],
    targets: [
        .testTarget(
            name: "PackageSmokeTests",
            dependencies: [.product(name: "AuroraKit", package: "AuroraKit")]
        ),
    ]
)
