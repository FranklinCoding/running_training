// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BuildNetwork",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../ReachCore")],
    targets: [
        .executableTarget(
            name: "BuildNetwork",
            dependencies: [.product(name: "ReachCore", package: "ReachCore")]
        )
    ]
)
