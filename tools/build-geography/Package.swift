// swift-tools-version:5.9
import PackageDescription

// Turns NYC Open Data's 2020 Neighborhood Tabulation Areas into the compact
// file the app bundles. Run on a Mac; never on a phone. See README.md here.
let package = Package(
    name: "BuildGeography",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../ReachCore")],
    targets: [
        .executableTarget(
            name: "BuildGeography",
            dependencies: [.product(name: "ReachCore", package: "ReachCore")]
        ),
    ]
)
